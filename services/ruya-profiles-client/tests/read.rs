//! The one-time reads against a Profiles1 on a connected pair.

use ruya_contract_test::profiles1::Profiles1;
use ruya_profiles_client::active_is_admin;

#[test]
fn only_an_active_admin_counts_as_one() {
    let (profiles1, service) = Profiles1::absent();
    let is_admin = || zbus::block_on(active_is_admin(&service));
    assert!(!is_admin(), "no answer approves nobody");
    profiles1.answer(Some(&["p1", "p2"]), Some(&[]));
    profiles1.admin("p1", "");
    profiles1.serve();
    for (active, admin) in [("p1", true), ("p2", false), ("", false)] {
        profiles1.activate(active);
        assert_eq!(is_admin(), admin, "active {active:?}");
    }
}
