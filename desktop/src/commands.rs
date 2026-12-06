//! Dedicated worker queue & request/report models for server-dispatched local commands.
//! Execution runs on a separate thread so long commands never block clipboard sync or WS pings.
mod runner;

use crate::session;
use serde_json::{json, Value};
use std::{
    collections::{HashMap, VecDeque},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Condvar, Mutex,
    },
};

pub const MAX_SEEN_IDS: usize = 256;
const MAX_QUEUED_COMMANDS: usize = 16;
pub const MIN_TIMEOUT_SEC: u64 = 1;
pub const MAX_TIMEOUT_SEC: u64 = 300;
pub const MIN_OUTPUT_BYTES: usize = 1024;
pub const MAX_OUTPUT_BYTES: usize = 256 * 1024;

#[derive(Clone, Debug)]
pub struct CommandRequest {
    pub command_id: String,
    pub device_id: String,
    pub command: String,
    pub shell: String,
    pub cwd: String,
    pub env: HashMap<String, String>,
    pub timeout_sec: u64,
    pub max_output_bytes: usize,
    pub expires_at_unix: u64,
}

impl CommandRequest {
    pub fn from_value(v: &Value) -> Result<Self, String> {
        let command_id = v["commandId"].as_str().unwrap_or("").trim().to_string();
        let command = v["command"].as_str().unwrap_or("").to_string();
        if command_id.is_empty() || command.trim().is_empty() {
            return Err("指令格式无效".into());
        }
        let mut env = HashMap::new();
        if let Some(map) = v["env"].as_object() {
            for (k, val) in map {
                if let Some(s) = val.as_str() {
                    env.insert(k.clone(), s.to_string());
                }
            }
        }
        Ok(Self {
            command_id,
            device_id: v["deviceId"].as_str().unwrap_or("").trim().to_string(),
            command,
            shell: v["shell"].as_str().unwrap_or("auto").trim().to_lowercase(),
            cwd: v["cwd"].as_str().unwrap_or("").trim().to_string(),
            env,
            timeout_sec: v["timeoutSec"]
                .as_u64()
                .unwrap_or(30)
                .clamp(MIN_TIMEOUT_SEC, MAX_TIMEOUT_SEC),
            max_output_bytes: (v["maxOutputBytes"].as_u64().unwrap_or(65536) as usize)
                .clamp(MIN_OUTPUT_BYTES, MAX_OUTPUT_BYTES),
            expires_at_unix: v["expiresAtUnix"].as_u64().unwrap_or(0),
        })
    }
}

#[derive(Clone, Debug)]
pub struct ExecReport {
    pub command_id: String,
    pub status: String,
    pub exit_code: Option<i32>,
    pub stdout: String,
    pub stderr: String,
    pub stdout_truncated: bool,
    pub stderr_truncated: bool,
    pub error: String,
    pub duration_ms: u64,
}

impl ExecReport {
    pub fn rejected(command_id: String, error: impl Into<String>) -> Self {
        Self {
            command_id,
            status: "rejected".into(),
            exit_code: None,
            stdout: String::new(),
            stderr: String::new(),
            stdout_truncated: false,
            stderr_truncated: false,
            error: error.into(),
            duration_ms: 0,
        }
    }

    pub fn expired(command_id: String) -> Self {
        Self {
            command_id,
            status: "expired".into(),
            exit_code: None,
            stdout: String::new(),
            stderr: String::new(),
            stdout_truncated: false,
            stderr_truncated: false,
            error: "指令已过期".into(),
            duration_ms: 0,
        }
    }

    pub fn failed(command_id: String, error: impl Into<String>, duration_ms: u64) -> Self {
        Self {
            command_id,
            status: "failed".into(),
            exit_code: None,
            stdout: String::new(),
            stderr: String::new(),
            stdout_truncated: false,
            stderr_truncated: false,
            error: error.into(),
            duration_ms,
        }
    }

    pub fn to_payload(&self, device_id: &str) -> Value {
        json!({
            "device_id": device_id,
            "status": self.status,
            "exit_code": self.exit_code,
            "stdout": self.stdout,
            "stderr": self.stderr,
            "stdout_truncated": self.stdout_truncated,
            "stderr_truncated": self.stderr_truncated,
            "error": self.error,
            "duration_ms": self.duration_ms,
            "executor_platform": std::env::consts::OS,
            "executor_version": env!("CARGO_PKG_VERSION"),
        })
    }
}

struct WorkQueue {
    jobs: VecDeque<(CommandRequest, Arc<AtomicBool>)>,
}

pub struct Executor {
    seen: VecDeque<String>,
    queue: Arc<(Mutex<WorkQueue>, Condvar)>,
    cancels: Arc<Mutex<HashMap<String, Arc<AtomicBool>>>>,
    reports: Arc<Mutex<VecDeque<ExecReport>>>,
}

impl Executor {
    pub fn new() -> Self {
        let queue = Arc::new((
            Mutex::new(WorkQueue {
                jobs: VecDeque::new(),
            }),
            Condvar::new(),
        ));
        let cancels: Arc<Mutex<HashMap<String, Arc<AtomicBool>>>> =
            Arc::new(Mutex::new(HashMap::new()));
        let reports: Arc<Mutex<VecDeque<ExecReport>>> = Arc::new(Mutex::new(VecDeque::new()));

        let worker_queue = Arc::clone(&queue);
        let worker_cancels = Arc::clone(&cancels);
        let worker_reports = Arc::clone(&reports);
        std::thread::Builder::new()
            .name("command-exec".into())
            .spawn(move || worker_loop(worker_queue, worker_cancels, worker_reports))
            .expect("failed to spawn command-exec worker");

        Self {
            seen: VecDeque::new(),
            queue,
            cancels,
            reports,
        }
    }

    pub fn is_seen(&self, command_id: &str) -> bool {
        self.seen.iter().any(|id| id == command_id)
    }

    pub fn mark_seen(&mut self, command_id: &str) -> bool {
        if self.is_seen(command_id) {
            return false;
        }
        if self.seen.len() >= MAX_SEEN_IDS {
            self.seen.pop_front();
        }
        self.seen.push_back(command_id.to_string());
        true
    }

    pub fn enqueue(&self, req: CommandRequest) -> Result<(), ExecReport> {
        let cancel = Arc::new(AtomicBool::new(false));
        let (lock, signal) = &*self.queue;
        let mut guard = lock.lock().unwrap();
        if guard.jobs.len() >= MAX_QUEUED_COMMANDS {
            return Err(ExecReport::failed(
                req.command_id,
                "本机待执行指令队列已满",
                0,
            ));
        }
        self.cancels
            .lock()
            .unwrap()
            .insert(req.command_id.clone(), Arc::clone(&cancel));
        guard.jobs.push_back((req, cancel));
        signal.notify_one();
        Ok(())
    }

    pub fn cancel(&self, command_id: &str) {
        if let Some(flag) = self.cancels.lock().unwrap().get(command_id) {
            flag.store(true, Ordering::Relaxed);
        }
    }

    pub fn take_reports(&self) -> Vec<ExecReport> {
        let mut guard = self.reports.lock().unwrap();
        guard.drain(..).collect()
    }
}

fn worker_loop(
    queue: Arc<(Mutex<WorkQueue>, Condvar)>,
    cancels: Arc<Mutex<HashMap<String, Arc<AtomicBool>>>>,
    reports: Arc<Mutex<VecDeque<ExecReport>>>,
) {
    let (lock, signal) = &*queue;
    loop {
        let (req, cancel) = {
            let mut guard = lock.lock().unwrap();
            while guard.jobs.is_empty() {
                guard = signal.wait(guard).unwrap();
            }
            guard.jobs.pop_front().unwrap()
        };
        let command_id = req.command_id.clone();
        if let Some(report) = runner::execute_command(&req, &cancel, session::now()) {
            let mut out = reports.lock().unwrap();
            if out.len() >= 64 {
                out.pop_front();
            }
            out.push_back(report);
            drop(out);
            crate::events::send(16, String::new());
        }
        cancels.lock().unwrap().remove(&command_id);
    }
}

#[cfg(test)]
mod tests;
