//! Cross-platform subprocess execution with process-tree kill and bounded UTF-8 capture.
use super::{
    CommandRequest, ExecReport, MAX_OUTPUT_BYTES, MAX_TIMEOUT_SEC, MIN_OUTPUT_BYTES,
    MIN_TIMEOUT_SEC,
};
use std::{
    io::Read,
    path::Path,
    process::{Child, Command, Stdio},
    sync::atomic::{AtomicBool, Ordering},
    time::{Duration, Instant},
};

const POLL_INTERVAL: Duration = Duration::from_millis(25);

#[cfg(unix)]
use std::os::unix::process::CommandExt;
#[cfg(windows)]
use std::os::windows::process::CommandExt;

#[cfg(unix)]
extern "C" {
    fn setpgid(pid: i32, pgid: i32) -> i32;
    fn kill(pid: i32, sig: i32) -> i32;
}

/// Execute one command synchronously. Returns `None` when cancelled by caller.
pub(super) fn execute_command(
    req: &CommandRequest,
    cancel: &AtomicBool,
    now_unix: u64,
) -> Option<ExecReport> {
    if cancel.load(Ordering::Relaxed) {
        return None;
    }
    if req.expires_at_unix > 0 && now_unix >= req.expires_at_unix {
        return Some(ExecReport::expired(req.command_id.clone()));
    }
    let mut cmd = match build_shell_command(&req.shell, &req.command) {
        Ok(c) => c,
        Err(msg) => return Some(ExecReport::rejected(req.command_id.clone(), msg)),
    };
    if !req.cwd.is_empty() {
        let path = Path::new(&req.cwd);
        if !path.is_dir() {
            return Some(ExecReport::failed(
                req.command_id.clone(),
                format!("工作目录不存在或不可访问: {}", req.cwd),
                0,
            ));
        }
        cmd.current_dir(path);
    }
    for (k, v) in &req.env {
        cmd.env(k, v);
    }
    cmd.stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());

    #[cfg(unix)]
    unsafe {
        cmd.pre_exec(|| {
            setpgid(0, 0);
            Ok(())
        });
    }
    #[cfg(windows)]
    {
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }

    let started = Instant::now();
    let mut child = match cmd.spawn() {
        Ok(c) => c,
        Err(e) => {
            return Some(ExecReport::failed(
                req.command_id.clone(),
                format!("启动本地指令失败: {e}"),
                started.elapsed().as_millis() as u64,
            ))
        }
    };

    let limit = req.max_output_bytes.clamp(MIN_OUTPUT_BYTES, MAX_OUTPUT_BYTES);
    let stdout_pipe = child.stdout.take();
    let stderr_pipe = child.stderr.take();
    let out_handle = std::thread::spawn(move || match stdout_pipe {
        Some(r) => read_capped(r, limit),
        None => (String::new(), false),
    });
    let err_handle = std::thread::spawn(move || match stderr_pipe {
        Some(r) => read_capped(r, limit),
        None => (String::new(), false),
    });

    let deadline =
        started + Duration::from_secs(req.timeout_sec.clamp(MIN_TIMEOUT_SEC, MAX_TIMEOUT_SEC));
    let mut timed_out = false;
    let mut cancelled = false;
    let mut exit_code: Option<i32> = None;

    loop {
        match child.try_wait() {
            Ok(Some(status)) => {
                exit_code = status.code();
                break;
            }
            Ok(None) => {
                if cancel.load(Ordering::Relaxed) {
                    cancelled = true;
                    kill_process_tree(&mut child);
                    let _ = child.wait();
                    break;
                }
                if Instant::now() >= deadline {
                    timed_out = true;
                    kill_process_tree(&mut child);
                    let _ = child.wait();
                    break;
                }
                std::thread::sleep(POLL_INTERVAL);
            }
            Err(_) => {
                kill_process_tree(&mut child);
                let _ = child.wait();
                break;
            }
        }
    }

    let (stdout, stdout_truncated) = out_handle.join().unwrap_or_default();
    let (stderr, stderr_truncated) = err_handle.join().unwrap_or_default();
    let duration_ms = started.elapsed().as_millis() as u64;

    if cancelled {
        return None;
    }
    if timed_out {
        return Some(ExecReport {
            command_id: req.command_id.clone(),
            status: "timed_out".into(),
            exit_code: None,
            stdout,
            stderr,
            stdout_truncated,
            stderr_truncated,
            error: format!("指令执行超时（上限 {} 秒）", req.timeout_sec),
            duration_ms,
        });
    }
    let succeeded = exit_code == Some(0);
    Some(ExecReport {
        command_id: req.command_id.clone(),
        status: if succeeded { "succeeded" } else { "failed" }.into(),
        exit_code,
        stdout,
        stderr,
        stdout_truncated,
        stderr_truncated,
        error: if succeeded {
            String::new()
        } else {
            format!(
                "进程退出码: {}",
                exit_code.map_or("unknown".into(), |c| c.to_string())
            )
        },
        duration_ms,
    })
}

#[cfg(unix)]
fn build_shell_command(shell: &str, script: &str) -> Result<Command, String> {
    let program = match shell {
        "" | "auto" | "sh" => "/bin/sh",
        "bash" => "/bin/bash",
        "zsh" => "/bin/zsh",
        other => return Err(format!("当前系统不支持 Shell: {other}")),
    };
    let mut cmd = Command::new(program);
    cmd.args(["-c", script]);
    Ok(cmd)
}

#[cfg(windows)]
fn build_shell_command(shell: &str, script: &str) -> Result<Command, String> {
    let utf8_prefix = "[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false); $OutputEncoding = [Console]::OutputEncoding; ";
    match shell {
        "" | "auto" | "powershell" => {
            let mut cmd = Command::new("powershell.exe");
            cmd.args([
                "-NoProfile",
                "-NonInteractive",
                "-ExecutionPolicy",
                "Bypass",
                "-Command",
                &format!("{utf8_prefix}{script}"),
            ]);
            Ok(cmd)
        }
        "pwsh" => {
            let mut cmd = Command::new("pwsh.exe");
            cmd.args([
                "-NoProfile",
                "-NonInteractive",
                "-Command",
                &format!("{utf8_prefix}{script}"),
            ]);
            Ok(cmd)
        }
        "cmd" => {
            let mut cmd = Command::new("cmd.exe");
            cmd.args(["/d", "/c", script]);
            Ok(cmd)
        }
        other => Err(format!("当前系统不支持 Shell: {other}")),
    }
}

#[cfg(unix)]
fn kill_process_tree(child: &mut Child) {
    let pgid = child.id() as i32;
    if pgid > 0 {
        unsafe {
            kill(-pgid, 9);
        }
    }
    let _ = child.kill();
}

#[cfg(windows)]
fn kill_process_tree(child: &mut Child) {
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
    let pid = child.id().to_string();
    let _ = Command::new("taskkill")
        .args(["/PID", &pid, "/T", "/F"])
        .creation_flags(CREATE_NO_WINDOW)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
    let _ = child.kill();
}

fn read_capped<R: Read>(mut reader: R, limit: usize) -> (String, bool) {
    let mut buf = Vec::new();
    let mut truncated = false;
    let mut chunk = [0u8; 4096];
    loop {
        match reader.read(&mut chunk) {
            Ok(0) => break,
            Ok(n) => {
                if buf.len() < limit {
                    let take = (limit - buf.len()).min(n);
                    buf.extend_from_slice(&chunk[..take]);
                    if take < n {
                        truncated = true;
                    }
                } else {
                    truncated = true;
                }
            }
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(_) => break,
        }
    }
    if truncated {
        trim_incomplete_utf8_tail(&mut buf);
    }
    (String::from_utf8_lossy(&buf).into_owned(), truncated)
}

fn trim_incomplete_utf8_tail(buf: &mut Vec<u8>) {
    // Drop a split multi-byte UTF-8 sequence at the truncation boundary (at most 3 bytes).
    let len = buf.len();
    let start = len.saturating_sub(4);
    for idx in (start..len).rev() {
        let b = buf[idx];
        if b < 0x80 {
            return;
        }
        if b >= 0xC0 {
            let expected = if b < 0xE0 {
                2
            } else if b < 0xF0 {
                3
            } else {
                4
            };
            if len - idx < expected {
                buf.truncate(idx);
            }
            return;
        }
    }
}
