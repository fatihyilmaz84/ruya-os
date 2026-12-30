//! The calls that write the controller profiles' files (06-input.md §7.1), in three steps: a draft
//! of the console profile's shelf is taken, the files are written on it without the router, and the
//! router takes it back and says what changed.
//!
//! Only one thread may make these calls, one at a time: nothing else may change a shelf between the
//! draft and its return. In the service that is the profile thread (`dbus::Shared`).

use super::{user_of, Backend, Notice, Router, Status};
use crate::book::{Book, SaveAnswer};
use crate::mapping::Confirm;
use ruya_ids::valid_profile_id;

pub trait ProfileChanges<B: Backend> {
    /// `f` on the router, which is held for `f` alone: never while a file is read or written.
    fn router<T>(&mut self, f: impl FnOnce(&mut Router<B>) -> T) -> T;

    /// `write` on a draft of the shelf of `profile`, then `say` with what it answered and whether
    /// the profiles or assignments are others now; `say` answers whether it announces them anyway.
    /// What did change is announced for every member, also after a failure (`settle` can bring what
    /// an earlier one left in the files): `ProfilesChanged`, the Confirm button.
    #[doc(hidden)]
    fn change<T>(
        &mut self,
        profile: &str,
        mut draft: Book,
        write: impl FnOnce(&mut Book) -> T,
        say: impl FnOnce(&mut Router<B>, &T, bool) -> bool,
    ) -> T {
        let out = write(&mut draft);
        draft.settle(profile);
        self.router(|r| {
            let before = r.active_mode();
            let changed = r.book.adopt(profile, draft);
            r.drain_book();
            if say(r, &out, changed) || changed {
                r.profiles_changed(profile);
            }
            if r.active_mode() != before {
                r.notices.push(Notice::ConfirmButtonChanged);
            }
        });
        out
    }

    /// The draft of `profile`; `None` when it is no profile account.
    #[doc(hidden)]
    fn account_draft(&mut self, profile: &str) -> Option<Book> {
        self.router(|r| r.console_ok(profile).then(|| r.book.draft(profile)))
    }

    /// `Input1.SaveProfile`.
    fn save_profile(&mut self, profile: &str, json: &str) -> SaveAnswer {
        let Some(draft) = self.account_draft(profile) else {
            return (Status::UnknownProfile, String::new(), Vec::new());
        };
        self.change(
            profile,
            draft,
            |book| book.save(profile, json),
            |r, answer, _| {
                let ok = answer.0 == Status::Ok;
                if ok {
                    r.journal(format!(
                        "controller profile {} of ruya-{profile} saved",
                        answer.1
                    ));
                }
                ok
            },
        )
    }

    /// `Input1.DeleteProfile`.
    fn delete_profile(&mut self, profile: &str, profile_id: &str) -> Status {
        let Some(draft) = self.account_draft(profile) else {
            return Status::UnknownProfile;
        };
        self.change(
            profile,
            draft,
            |book| book.delete(profile, profile_id),
            |r, &status, _| {
                if status == Status::Ok {
                    r.journal(format!(
                        "controller profile {profile_id} of ruya-{profile} deleted"
                    ));
                }
                status == Status::Ok
            },
        )
    }

    /// `Input1.AssignProfile`: for all games, or for one item (`Level::parse`).
    fn assign_profile(
        &mut self,
        profile: &str,
        scope: &str,
        scope_id: &str,
        profile_id: &str,
    ) -> Status {
        let Some(draft) = self.account_draft(profile) else {
            return Status::UnknownProfile;
        };
        self.change(
            profile,
            draft,
            |book| book.assign(profile, scope, scope_id, profile_id),
            |r, &status, _| {
                if status == Status::Ok {
                    let slot = if scope_id.is_empty() {
                        "all controllers"
                    } else {
                        scope_id
                    };
                    r.journal(format!(
                        "{}'s {scope} controller profile for {slot} is '{profile_id}'",
                        user_of(profile)
                    ));
                }
                status == Status::Ok
            },
        )
    }

    /// `Input1.SetConfirmButton`: `mode` is "family" | "south" | "east" for one controller
    /// (`device`, a stable id; it need not be connected) of a profile account (RUY-603). It applies
    /// from that pad's next press on; a key held now is released as it was pressed.
    fn set_confirm_button(&mut self, profile: &str, device: &str, mode: &str) -> Status {
        let Some(draft) = self.account_draft(profile) else {
            return Status::UnknownProfile;
        };
        let Some(mode) = Confirm::parse(mode) else {
            return Status::Invalid;
        };
        if !crate::profile::valid_device(device) {
            return Status::Invalid;
        }
        self.change(
            profile,
            draft,
            |book| book.set_confirm_button(profile, device, mode),
            |r, &status, _| {
                if status == Status::Ok {
                    r.journal(format!(
                        "confirm button of ruya-{profile} on {device}: {}",
                        mode.as_str()
                    ));
                }
                false
            },
        )
    }

    /// `Input1.ForgetItemControls`: the controls of one item go, for every slot. One
    /// `ProfilesChanged` when there was something.
    fn forget_item_controls(&mut self, profile: &str, item: &str) -> Status {
        let Some(draft) = self.account_draft(profile) else {
            return Status::UnknownProfile;
        };
        if ruya_ids::parse_item(item).is_none() {
            return Status::Invalid;
        }
        self.change(
            profile,
            draft,
            |book| book.forget_item(profile, item),
            |r, &status, changed| {
                if changed && status == Status::Ok {
                    let user = user_of(profile);
                    r.journal(format!("{user}'s controls for {item} removed"));
                }
                false
            },
        )
    }

    /// `Input1.ForgetConsoleProfile` (RUY-468): the console profile (deleted, or a guest that went)
    /// loses its controller profiles. Not a profile account check: the account is gone by now; the
    /// id rule alone keeps the removal inside the state directory. A pad still seated with it takes
    /// `default`, as a profile without files does; one `ProfilesChanged` (also after a failure:
    /// what was read of it is dropped either way).
    fn forget_console_profile(&mut self, profile: &str) -> Status {
        if !valid_profile_id(profile) {
            return Status::Invalid;
        }
        let draft = self.router(|r| r.book.draft(profile));
        self.change(
            profile,
            draft,
            |book| book.forget(profile),
            |r, &status, _| {
                r.console_forgotten(profile, status);
                true
            },
        )
    }

    /// `Input1.StoredConsoleProfiles`: the console profiles with a directory of controller
    /// profiles (the shell's start sweep, RUY-468).
    fn stored_console_profiles(&mut self) -> (Status, Vec<String>) {
        // No console profile's shelf is concerned: "" is no id.
        let draft = self.router(|r| r.book.draft(""));
        match self.change("", draft, Book::stored_consoles, |_, _, _| false) {
            Ok(list) => (Status::Ok, list),
            Err(status) => (status, Vec::new()),
        }
    }
}

/// The router's tests make these calls at once; the service only on its profile thread.
#[cfg(test)]
impl<B: Backend> ProfileChanges<B> for Router<B> {
    fn router<T>(&mut self, f: impl FnOnce(&mut Router<B>) -> T) -> T {
        f(self)
    }
}
