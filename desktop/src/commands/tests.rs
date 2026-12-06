use super::{runner::execute_command, *};
use std::collections::HashMap;
use std::sync::atomic::AtomicBool;
use std::time::{Duration, Instant};

fn req(command: &str) -> CommandRequest {
    CommandRequest {
        command_id: "cmd_test_1".into(),
        device_id: "dev_1".into(),
        command: command.into(),
        shell: "auto".into(),
        cwd: String::new(),
        env: HashMap::new(),
        timeout_sec: 10,
        max_output_bytes: 4096,
        expires_at_unix: 0,
    }
}

#[test]
fn executes_command_with_stdout_stderr_env_and_cwd() {
    let mut r = req(if cfg!(windows) {
        "Write-Output \"VAL=$env:SC_TEST_VAR\"; [Console]::Error.WriteLine('err-line')"
    } else {
        "printf 'VAL=%s\\n' \"$SC_TEST_VAR\"; printf 'err-line\\n' >&2"
    });
    r.env.insert("SC_TEST_VAR".into(), "ok-42".into());
    r.cwd = std::env::temp_dir().to_string_lossy().into_owned();

    let cancel = AtomicBool::new(false);
    let report = execute_command(&r, &cancel, 1000).expect("should produce report");
    assert_eq!(report.status, "succeeded");
    assert_eq!(report.exit_code, Some(0));
    assert!(report.stdout.contains("VAL=ok-42"), "stdout was: {}", report.stdout);
    assert!(report.stderr.contains("err-line"), "stderr was: {}", report.stderr);
    assert!(!report.stdout_truncated);
    assert!(!report.stderr_truncated);
}

#[test]
fn captures_nonzero_exit_code_as_failed() {
    let r = req("exit 7");
    let cancel = AtomicBool::new(false);
    let report = execute_command(&r, &cancel, 1000).unwrap();
    assert_eq!(report.status, "failed");
    assert_eq!(report.exit_code, Some(7));
}

#[test]
fn timeout_kills_process_tree_and_reports_timed_out() {
    let mut r = req(if cfg!(windows) {
        "Start-Sleep -Seconds 30"
    } else {
        "sleep 30"
    });
    r.timeout_sec = 1;
    let cancel = AtomicBool::new(false);
    let started = Instant::now();
    let report = execute_command(&r, &cancel, 1000).unwrap();
    let elapsed = started.elapsed();
    assert_eq!(report.status, "timed_out");
    assert!(elapsed < Duration::from_secs(6), "timeout took too long: {elapsed:?}");
}

#[test]
fn cancel_flag_terminates_running_command_promptly() {
    let mut r = req(if cfg!(windows) {
        "Start-Sleep -Seconds 30"
    } else {
        "sleep 30"
    });
    r.timeout_sec = 30;
    let cancel = Arc::new(AtomicBool::new(false));
    let cancel_bg = Arc::clone(&cancel);
    std::thread::spawn(move || {
        std::thread::sleep(Duration::from_millis(200));
        cancel_bg.store(true, Ordering::Relaxed);
    });
    let started = Instant::now();
    let result = execute_command(&r, &cancel, 1000);
    assert!(result.is_none());
    assert!(started.elapsed() < Duration::from_secs(5));
}

#[test]
fn truncates_large_utf8_output_cleanly_within_limit() {
    let mut r = req(if cfg!(windows) {
        "'中' * 600"
    } else {
        "i=0; while [ $i -lt 600 ]; do printf '中'; i=$((i+1)); done"
    });
    r.max_output_bytes = 1024;
    let cancel = AtomicBool::new(false);
    let report = execute_command(&r, &cancel, 1000).unwrap();
    assert_eq!(report.status, "succeeded");
    assert!(report.stdout_truncated);
    assert!(report.stdout.len() <= 1024);
    assert!(!report.stdout.contains('\u{FFFD}'));
}

#[test]
fn rejects_expired_invalid_cwd_and_unsupported_shell() {
    let cancel = AtomicBool::new(false);

    let mut expired = req("echo hi");
    expired.expires_at_unix = 999;
    let rep = execute_command(&expired, &cancel, 1000).unwrap();
    assert_eq!(rep.status, "expired");

    let mut bad_cwd = req("echo hi");
    bad_cwd.cwd = "/definitely/nonexistent/shared-clipboard-dir-9999".into();
    let rep = execute_command(&bad_cwd, &cancel, 1000).unwrap();
    assert_eq!(rep.status, "failed");

    let mut bad_shell = req("echo hi");
    bad_shell.shell = if cfg!(windows) { "zsh".into() } else { "cmd".into() };
    let rep = execute_command(&bad_shell, &cancel, 1000).unwrap();
    assert_eq!(rep.status, "rejected");
}

#[test]
fn seen_id_deduplication_is_bounded() {
    let mut seen: VecDeque<String> = VecDeque::new();
    for i in 0..(MAX_SEEN_IDS + 5) {
        let id = format!("cmd_{i}");
        if seen.len() >= MAX_SEEN_IDS {
            seen.pop_front();
        }
        seen.push_back(id);
    }
    assert_eq!(seen.len(), MAX_SEEN_IDS);
    assert!(!seen.iter().any(|s| s == "cmd_0"));
    assert!(seen.iter().any(|s| s == "cmd_260"));
}
