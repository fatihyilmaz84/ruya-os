//! What the service manager says about the system, asked as the service asks it.

use ruya_contract_test::pair::{served, within_a_minute};
use ruya_store::shutdown::{going_down, MANAGER_PATH};

struct Manager(&'static str);

#[zbus::interface(name = "org.freedesktop.systemd1.Manager")]
impl Manager {
    #[zbus(property)]
    fn system_state(&self) -> &str {
        self.0
    }
}

#[test]
fn only_a_system_that_is_stopping_goes_down() {
    within_a_minute(async {
        for (state, down) in [("stopping", true), ("running", false), ("degraded", false)] {
            let (_manager, client) = served(MANAGER_PATH, Manager(state)).await;
            assert_eq!(going_down(&client).await, down, "{state}");
        }
    });
}

#[test]
fn without_an_answer_it_does_not() {
    within_a_minute(async {
        let (_manager, client) = served("/elsewhere", Manager("stopping")).await;
        assert!(!going_down(&client).await);
    });
}
