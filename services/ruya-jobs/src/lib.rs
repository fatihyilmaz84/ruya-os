//! What every service with ADR-026 v2 jobs needs the same way: the served job record and its
//! `a{sv}` (`record`, RUY-1312), the smoothed download rate of a job and its ETA (`rate`, RUY-29)
//! and the per-day totals behind `GetDownloadStats` (`ledger`). Pure apart from `ledger::load`;
//! the caller owns the file's path, how long days are kept, and writing it.

pub mod ledger;
pub mod rate;
pub mod record;
