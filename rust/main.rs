mod activity;
mod credentials;
mod i18n;
mod model;
mod runtime;
mod ui;

fn main() -> std::process::ExitCode {
    if let Some(socket) = std::env::var_os("MYTUNNEL_ASKPASS_SOCKET") {
        return if credentials::answer(&socket).is_ok() {
            std::process::ExitCode::SUCCESS
        } else {
            std::process::ExitCode::FAILURE
        };
    }
    match ui::run() {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(message) => {
            eprintln!("MyTunnel: {message}");
            std::process::ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod live_tests;
