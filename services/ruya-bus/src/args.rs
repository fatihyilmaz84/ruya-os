//! What a service was started for, read before it touches the bus or any state (RUY-2270).

/// The words a program takes. `text` is printed whole for `--help`.
pub struct Usage {
    pub text: &'static str,
    /// The first arguments that start something else than the service.
    pub modes: &'static [Mode],
}

/// A first argument that starts something else than the service.
pub struct Mode {
    word: &'static str,
    takes_args: bool,
}

impl Mode {
    /// Nothing may follow the word.
    pub const fn alone(word: &'static str) -> Self {
        Self {
            word,
            takes_args: false,
        }
    }

    /// What follows the word is the mode's own to read, `--help` too (an app's arguments).
    pub const fn with_args(word: &'static str) -> Self {
        Self {
            word,
            takes_args: true,
        }
    }
}

/// What the arguments ask for.
#[derive(Debug, PartialEq, Eq)]
pub enum Start {
    /// The service, on the session bus (development) when `session`.
    Service { session: bool },
    /// One of the [`Usage::modes`], with what follows its word.
    Mode {
        word: &'static str,
        args: Vec<String>,
    },
}

#[derive(Debug, PartialEq, Eq)]
enum Stop {
    Help,
    Unknown(String),
}

impl Usage {
    /// What this process was started for. `--help` prints the usage and ends the process with 0; an argument nobody
    /// knows prints it on stderr and ends it with 2.
    pub fn read(&self) -> Start {
        let args: Vec<String> = std::env::args().skip(1).collect();
        match self.parse(&args) {
            Ok(start) => start,
            Err(Stop::Help) => {
                println!("{}", self.text);
                std::process::exit(0)
            }
            Err(Stop::Unknown(arg)) => {
                eprintln!("unknown argument: {arg}\n{}", self.text);
                std::process::exit(2)
            }
        }
    }

    fn parse(&self, args: &[String]) -> Result<Start, Stop> {
        let mode = |first: &String| self.modes.iter().find(|m| m.word == first);
        if let Some((first, rest)) = args.split_first() {
            if let Some(mode) = mode(first) {
                return match rest {
                    [next, ..] if !mode.takes_args => Err(stop_at(next)),
                    _ => Ok(Start::Mode {
                        word: mode.word,
                        args: rest.to_vec(),
                    }),
                };
            }
        }
        match args.iter().find(|arg| *arg != "--session") {
            Some(arg) => Err(stop_at(arg)),
            None => Ok(Start::Service {
                session: !args.is_empty(),
            }),
        }
    }
}

/// What a service with no mode of its own was started for: whether it serves on the session bus. Otherwise as
/// [`Usage::read`].
pub fn session_or_end(text: &'static str) -> bool {
    let usage = Usage { text, modes: &[] };
    matches!(usage.read(), Start::Service { session: true })
}

fn stop_at(arg: &str) -> Stop {
    match arg {
        "--help" | "-h" => Stop::Help,
        other => Stop::Unknown(other.to_owned()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const USAGE: Usage = Usage {
        text: "usage",
        modes: &[Mode::alone("--helper"), Mode::with_args("app-run")],
    };

    fn parse(args: &[&str]) -> Result<Start, Stop> {
        USAGE.parse(&args.iter().map(|a| (*a).to_owned()).collect::<Vec<_>>())
    }

    #[test]
    fn no_argument_is_the_service_and_session_its_development_mode() {
        assert_eq!(parse(&[]), Ok(Start::Service { session: false }));
        let dev = Ok(Start::Service { session: true });
        assert_eq!(parse(&["--session"]), dev);
    }

    #[test]
    fn help_and_an_unknown_argument_never_start_the_service() {
        let unknown = |arg: &str| Err(Stop::Unknown(arg.to_owned()));
        assert_eq!(parse(&["--help"]), Err(Stop::Help));
        assert_eq!(parse(&["--session", "-h"]), Err(Stop::Help));
        assert_eq!(parse(&["--sesion"]), unknown("--sesion"));
        assert_eq!(parse(&["--session", "more"]), unknown("more"));
        assert_eq!(parse(&[""]), unknown(""));
    }

    #[test]
    fn a_mode_is_the_first_argument_and_owns_what_follows_only_when_it_takes_it() {
        let mode = |word, args: &[&str]| {
            let args = args.iter().map(|a| (*a).to_owned()).collect();
            Ok(Start::Mode { word, args })
        };
        assert_eq!(parse(&["--helper"]), mode("--helper", &[]));
        assert_eq!(parse(&["--helper", "--help"]), Err(Stop::Help));
        let more = Err(Stop::Unknown("x".to_owned()));
        assert_eq!(parse(&["--helper", "x"]), more);
        let app = ["org.example.App", "--help"];
        let given = ["app-run", app[0], app[1]];
        assert_eq!(parse(&given), mode("app-run", &app));
        let late = Err(Stop::Unknown("--helper".to_owned()));
        assert_eq!(parse(&["--session", "--helper"]), late);
    }
}
