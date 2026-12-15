use super::*;
use std::sync::Mutex;

static EVENT_QUEUE_LOCK: Mutex<()> = Mutex::new(());

#[test]
fn fresh_sign_in_does_not_clobber_local_clipboard() {
    assert!(!should_apply_reconnect_item(""));
    assert!(should_apply_reconnect_item("item-123"));
}

#[test]
fn manual_sync_upgrades_coalesced_auto_capture_event() {
    let _guard = EVENT_QUEUE_LOCK.lock().unwrap();
    while crate::events::receive(Duration::from_millis(1)).is_some() {}
    crate::events::discard_clipboard();
    crate::events::send(2, String::new());
    crate::events::send(2, "manual".into());
    let received = crate::events::receive(Duration::from_millis(50));
    assert_eq!(received, Some((2, "manual".into())));
}

#[test]
fn history_path_encodes_utf8_query_and_pagination() {
    assert_eq!(
        history::history_path(50, 0, ""),
        "/clipboard/history?limit=50&offset=0&metadata_only=true"
    );
    assert_eq!(
        history::history_path(50, 100, "  中文 50%&a+b "),
        "/clipboard/history?limit=50&offset=100&metadata_only=true&q=%E4%B8%AD%E6%96%87%2050%25%26a%2Bb"
    );
}

#[test]
fn parse_history_page_supports_new_envelope_and_legacy_fallback() {
    let envelope = json!({
        "code": 1,
        "data": [{"id": "a"}, {"id": "b"}],
        "total": 120,
        "hasMore": true
    });
    let (rows, total, has_more) = history::parse_history_page(&envelope, 50, 50);
    assert_eq!(rows.len(), 2);
    assert_eq!(total, 120);
    assert!(has_more);

    let legacy = json!({
        "code": 1,
        "data": [{"id": "a"}]
    });
    let (rows, total, has_more) = history::parse_history_page(&legacy, 0, 50);
    assert_eq!(rows.len(), 1);
    assert_eq!(total, 1);
    assert!(!has_more);
}

#[test]
fn search_events_coalesce_to_latest_query() {
    let _guard = EVENT_QUEUE_LOCK.lock().unwrap();
    while crate::events::receive(Duration::from_millis(1)).is_some() {}
    crate::events::send(18, "hel".into());
    crate::events::send(18, "hello".into());
    let received = crate::events::receive(Duration::from_millis(50));
    assert_eq!(received, Some((18, "hello".into())));
}
