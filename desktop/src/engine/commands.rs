//! Engine integration for server-dispatched local command execution.
use super::Runtime;
use crate::{
    commands::{CommandRequest, ExecReport},
    platform as p,
    session::{self, EXPIRED},
};
use serde_json::{json, Value};

const MAX_PENDING_REPORTS: usize = 64;

impl Runtime {
    pub(super) fn capabilities(&self) -> Value {
        if self.state.remote_exec_enabled {
            json!(["command_exec"])
        } else {
            json!([])
        }
    }

    pub(super) fn set_remote_exec(&mut self, enabled: bool) -> Result<(), String> {
        if self.state.remote_exec_enabled == enabled {
            p::remote_exec(enabled);
            return Ok(());
        }
        self.state.remote_exec_enabled = enabled;
        self.state.save()?;
        p::remote_exec(enabled);
        if !self.state.token.is_empty() && !self.state.paused {
            self.reconnect();
        }
        p::status(if enabled {
            "已开启远程指令执行"
        } else {
            "已关闭远程指令执行"
        });
        Ok(())
    }

    pub(super) fn pull_pending_commands(&mut self) -> Result<(), String> {
        if !self.state.remote_exec_enabled || self.state.token.is_empty() || self.state.paused {
            return Ok(());
        }
        let path = format!("/clipboard/commands/pending?device_id={}", self.state.device);
        let rows = match self.call("GET", &path, &Value::Null) {
            Ok(v) => v,
            Err(e) if e == EXPIRED => return Err(e),
            Err(_) => return Ok(()),
        };
        if let Some(items) = rows.as_array() {
            for item in items {
                self.handle_remote_command(item.clone())?;
            }
        }
        Ok(())
    }

    pub(super) fn handle_remote_command(&mut self, payload: Value) -> Result<(), String> {
        let req = match CommandRequest::from_value(&payload) {
            Ok(r) => r,
            Err(_) => return Ok(()),
        };
        if !req.device_id.is_empty() && req.device_id != self.state.device {
            return Ok(());
        }
        if self.executor.is_seen(&req.command_id) {
            return Ok(());
        }
        if !self.state.remote_exec_enabled {
            self.executor.mark_seen(&req.command_id);
            self.queue_report(ExecReport::rejected(
                req.command_id,
                "本机未开启远程指令执行权限",
            ));
            return self.flush_command_reports();
        }
        if req.expires_at_unix > 0 && session::now() >= req.expires_at_unix {
            self.executor.mark_seen(&req.command_id);
            self.queue_report(ExecReport::expired(req.command_id));
            return self.flush_command_reports();
        }

        let claim_path = format!("/clipboard/commands/{}/running", req.command_id);
        let claim_body = json!({
            "device_id": self.state.device,
            "executor_platform": std::env::consts::OS,
            "executor_version": env!("CARGO_PKG_VERSION"),
        });
        match self.call("POST", &claim_path, &claim_body) {
            Ok(data) => {
                self.executor.mark_seen(&req.command_id);
                if data["shouldRun"] != true {
                    return Ok(());
                }
            }
            Err(e) if e == EXPIRED => return Err(e),
            Err(_) => return Ok(()),
        }

        if let Err(report) = self.executor.enqueue(req) {
            self.queue_report(report);
            self.flush_command_reports()?;
        }
        Ok(())
    }

    pub(super) fn handle_remote_cancel(&self, payload: Value) {
        if let Some(id) = payload["commandId"].as_str().filter(|s| !s.is_empty()) {
            self.executor.cancel(id);
        }
    }

    fn queue_report(&mut self, report: ExecReport) {
        if self.pending_reports.len() >= MAX_PENDING_REPORTS {
            self.pending_reports.pop_front();
        }
        self.pending_reports.push_back(report);
    }

    pub(super) fn flush_command_reports(&mut self) -> Result<(), String> {
        for report in self.executor.take_reports() {
            self.queue_report(report);
        }
        if self.state.token.is_empty() {
            return Ok(());
        }
        while let Some(front) = self.pending_reports.front().cloned() {
            let path = format!("/clipboard/commands/{}/result", front.command_id);
            let body = front.to_payload(&self.state.device);
            match self.call("POST", &path, &body) {
                Ok(_) => {
                    self.pending_reports.pop_front();
                }
                Err(e) if e == EXPIRED => return Err(e),
                Err(e) if e.contains("（400）") || e.contains("（404）") || e == "服务器拒绝请求" => {
                    self.pending_reports.pop_front();
                }
                Err(_) => break,
            }
        }
        Ok(())
    }
}
