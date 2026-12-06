//! History list & detail loading for the desktop window.
use super::Runtime;
use crate::{content, endpoints::endpoint, legacy, platform as p};
use serde_json::Value;

impl Runtime {
    pub(super) fn load_history(&mut self) -> Result<(), String> {
        if self.state.token.is_empty() {
            return Err("请先登录".into());
        }
        self.restore_legacy_keys()?;
        let rows = self.call(
            "GET",
            "/clipboard/history?limit=50&metadata_only=true",
            &Value::Null,
        )?;
        self.history = rows.as_array().cloned().unwrap_or_default();
        let labels = self
            .history
            .iter()
            .map(|v| {
                // Fetch one text body at a time; retain only its short label.
                let full = if v["encrypted"] == true && v["contentType"] == "text" {
                    p::request(
                        "GET",
                        &endpoint(&format!(
                            "/clipboard/item/{}",
                            v["id"].as_str().unwrap_or("")
                        )),
                        &self.state.token,
                        &Value::Null,
                    )
                    .unwrap_or(v.clone())
                } else {
                    v.clone()
                };
                (
                    v["id"].as_str().unwrap_or("").to_string(),
                    legacy::summary(
                        &legacy::decrypt(full, &self.legacy_keys).unwrap_or(v.clone()),
                    ),
                )
            })
            .collect::<Vec<_>>();
        p::history(&labels);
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
