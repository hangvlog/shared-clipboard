//! History list, search, pagination & detail loading for the desktop window.
use super::Runtime;
use crate::{content, endpoints::endpoint, legacy, platform as p};
use serde_json::Value;
use std::collections::HashSet;

pub(super) const HISTORY_PAGE_SIZE: usize = 50;

pub(super) fn percent_encode(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for byte in input.as_bytes() {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.' | b'~') {
            out.push(*byte as char);
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

pub(super) fn history_path(limit: usize, offset: usize, query: &str) -> String {
    let mut path = format!("/clipboard/history?limit={limit}&offset={offset}&metadata_only=true");
    let trimmed = query.trim();
    if !trimmed.is_empty() {
        path.push_str("&q=");
        path.push_str(&percent_encode(trimmed));
    }
    path
}

pub(super) fn parse_history_page(
    envelope: &Value,
    offset: usize,
    limit: usize,
) -> (Vec<Value>, usize, bool) {
    let rows = envelope["data"].as_array().cloned().unwrap_or_default();
    let total = envelope["total"]
        .as_u64()
        .map(|n| n as usize)
        .unwrap_or(offset + rows.len());
    let has_more = envelope["hasMore"]
        .as_bool()
        .unwrap_or_else(|| rows.len() >= limit && offset + rows.len() < total);
    (rows, total, has_more)
}

impl Runtime {
    pub(super) fn clear_history(&mut self) {
        self.history.clear();
        self.history_labels.clear();
        self.history_query.clear();
        self.history_has_more = false;
        self.history_total = 0;
    }

    pub(super) fn auto_refresh_history(&mut self) -> Result<(), String> {
        if self.history_visible
            && self.history_query.is_empty()
            && self.history.len() <= HISTORY_PAGE_SIZE
        {
            return self.load_history(true);
        }
        Ok(())
    }

    pub(super) fn search_history(&mut self, query: &str) -> Result<(), String> {
        self.history_query = query.trim().to_string();
        self.load_history(true)
    }

    pub(super) fn load_more_history(&mut self) -> Result<(), String> {
        if !self.history_has_more {
            p::history(&self.history_labels, self.history_total, false);
            return Ok(());
        }
        self.load_history(false)
    }

    pub(super) fn load_history(&mut self, reset: bool) -> Result<(), String> {
        if self.state.token.is_empty() {
            return Err("请先登录".into());
        }
        if reset {
            self.restore_legacy_keys()?;
        }
        let offset = if reset { 0 } else { self.history.len() };
        let path = history_path(HISTORY_PAGE_SIZE, offset, &self.history_query);
        let envelope = self.call_envelope("GET", &path, &Value::Null)?;
        let (rows, total, has_more) = parse_history_page(&envelope, offset, HISTORY_PAGE_SIZE);

        let mut existing: HashSet<String> = if reset {
            self.history.clear();
            self.history_labels.clear();
            HashSet::new()
        } else {
            self.history
                .iter()
                .filter_map(|v| v["id"].as_str().map(str::to_string))
                .collect()
        };

        let fetched_empty = rows.is_empty();
        for v in rows {
            let id = v["id"].as_str().unwrap_or("").to_string();
            if !id.is_empty() && !existing.insert(id.clone()) {
                continue;
            }
            // Fetch one text body at a time; retain only its short label.
            let full = if v["encrypted"] == true && v["contentType"] == "text" {
                p::request(
                    "GET",
                    &endpoint(&format!("/clipboard/item/{id}")),
                    &self.state.token,
                    &Value::Null,
                )
                .unwrap_or_else(|_| v.clone())
            } else {
                v.clone()
            };
            let summary =
                legacy::summary(&legacy::decrypt(full, &self.legacy_keys).unwrap_or(v.clone()));
            self.history.push(v);
            self.history_labels.push((id, summary));
        }

        self.history_total = total.max(self.history.len());
        self.history_has_more = !fetched_empty && has_more;
        p::history(
            &self.history_labels,
            self.history_total,
            self.history_has_more,
        );
        Ok(())
    }

    pub(super) fn load_detail(&mut self, data: &str) {
        if let Some(item) = content::selected(&self.history, data) {
            let id = item["id"].as_str().unwrap_or("").to_string();
            let result = self
                .call("GET", &format!("/clipboard/item/{id}"), &Value::Null)
                .and_then(|item| content::decode(item, &self.legacy_keys));
            let id = id.as_str();
            match result {
                Ok((text, image)) => p::detail(id, &text, &image, true),
                Err(e) => p::detail(id, &e, &[], false),
            }
        }
    }
}
