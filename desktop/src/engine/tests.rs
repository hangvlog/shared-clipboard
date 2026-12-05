use super::*;

#[test]
fn fresh_sign_in_does_not_clobber_local_clipboard() {
    assert!(!should_apply_reconnect_item(""));
    assert!(should_apply_reconnect_item("item-123"));
}

#[test]
fn manual_sync_upgrades_coalesced_auto_capture_event() {
    crate::events::discard_clipboard();
    crate::events::send(2, String::new());
    crate::events::send(2, "manual".into());
    let received = crate::events::receive(Duration::from_millis(50));
    assert_eq!(received, Some((2, "manual".into())));
}
