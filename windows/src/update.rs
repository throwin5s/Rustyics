//! The update check.
//!
//! GitHub knows which build is newest, so a copy that was downloaded can say
//! so instead of the reader having to come back and look. Nothing is sent but
//! the request itself: no ids, no usage, no project.

use std::io::Read;
use std::sync::Arc;
use std::time::Duration;

/// The version this copy was built from.
pub const CURRENT: &str = env!("CARGO_PKG_VERSION");
/// Where a person goes when the check cannot help.
pub const RELEASES: &str = "https://github.com/throwin5s/Rustyics/releases/latest";
const LATEST_RELEASE: &str = "https://api.github.com/repos/throwin5s/Rustyics/releases/latest";
const RELEASE_ASSET: &str = "Rustyics-Windows-x64.zip";
const SETUP_ASSET: &str = "Rustyics-Setup";

#[derive(Clone, Debug, PartialEq)]
pub struct Release {
    pub version: String,
    /// The installer when the release has one, otherwise the zip, otherwise
    /// the release page.
    pub download: String,
    pub page: String,
    /// True when the download is the setup program, which upgrades in place.
    pub installer: bool,
}

/// Asks GitHub for the latest release. `Ok(None)` means this copy is current.
pub fn check() -> Result<Option<Release>, String> {
    // The shortcut `ureq::get` only knows HTTPS when the rustls feature is on;
    // this build uses the Windows certificate store, so the agent is built by
    // hand with that connector.
    let tls = ureq::native_tls::TlsConnector::new()
        .map_err(|error| format!("Could not start a secure connection. {error}"))?;
    let agent = ureq::AgentBuilder::new()
        .tls_connector(Arc::new(tls))
        .timeout_connect(Duration::from_secs(6))
        .timeout(Duration::from_secs(12))
        .build();
    let response = agent
        .get(LATEST_RELEASE)
        .set("User-Agent", concat!("Rustyics/", env!("CARGO_PKG_VERSION")))
        .set("Accept", "application/vnd.github+json")
        .call()
        .map_err(|error| match error {
            ureq::Error::Status(404, _) => {
                "No release has been published to compare with yet.".to_string()
            }
            ureq::Error::Status(code, _) => {
                format!("GitHub answered with status {code}. Try again later.")
            }
            other => format!("Could not reach GitHub. {other}"),
        })?;
    let mut body = String::new();
    response
        .into_reader()
        .take(256 * 1024)
        .read_to_string(&mut body)
        .map_err(|error| format!("Could not read GitHub's reply. {error}"))?;
    newest(&body)
}

/// Reads the release out of the GitHub reply. Split from [`check`] so the
/// parsing can be tested without a network.
fn newest(body: &str) -> Result<Option<Release>, String> {
    let json: serde_json::Value = serde_json::from_str(body)
        .map_err(|error| format!("GitHub's reply could not be read. {error}"))?;
    let tag = json
        .get("tag_name")
        .and_then(|value| value.as_str())
        .unwrap_or_default();
    let version = version_of(tag);
    if version.is_empty() {
        return Ok(None);
    }
    let page = json
        .get("html_url")
        .and_then(|value| value.as_str())
        .filter(|url| url.starts_with("https://"))
        .unwrap_or(RELEASES)
        .to_string();
    let assets = json.get("assets").and_then(|value| value.as_array());
    // An installed copy is better served by the installer, which closes the app
    // and puts the new build in the same place; the zip stays the fallback for
    // anyone who downloaded the portable one.
    let setup = assets.and_then(|assets| {
        assets
            .iter()
            .find(|asset| {
                name(asset).is_some_and(|name| {
                    name.starts_with(SETUP_ASSET) && name.ends_with(".exe")
                })
            })
            .and_then(download_url)
    });
    let (download, installer) = match setup {
        Some(url) => (url.to_string(), true),
        None => {
            let zip = assets.and_then(|assets| {
                assets
                    .iter()
                    .find(|asset| name(asset) == Some(RELEASE_ASSET))
                    .or_else(|| {
                        assets.iter().find(|asset| {
                            name(asset).is_some_and(|name| name.ends_with(".zip"))
                        })
                    })
                    .and_then(download_url)
            });
            (zip.unwrap_or(&page).to_string(), false)
        }
    };
    if !is_newer(&version, CURRENT) {
        return Ok(None);
    }
    Ok(Some(Release {
        version,
        download,
        page,
        installer,
    }))
}

fn name(asset: &serde_json::Value) -> Option<&str> {
    asset.get("name").and_then(|value| value.as_str())
}

fn download_url(asset: &serde_json::Value) -> Option<&str> {
    asset
        .get("browser_download_url")
        .and_then(|value| value.as_str())
        .filter(|url| url.starts_with("https://"))
}

/// `windows-v0.2.0` and `v0.2.0` both mean 0.2.0.
fn version_of(tag: &str) -> String {
    let start = tag
        .find(|character: char| character.is_ascii_digit())
        .unwrap_or(tag.len());
    tag[start..].trim().to_string()
}

/// Numeric comparison of dotted versions: 0.10.0 is newer than 0.9.1, which a
/// string comparison gets wrong.
fn is_newer(candidate: &str, current: &str) -> bool {
    fn parts(text: &str) -> Vec<u64> {
        text.split(['.', '-', '+'])
            .map(|part| {
                part.chars()
                    .take_while(|character| character.is_ascii_digit())
                    .collect::<String>()
                    .parse()
                    .unwrap_or(0)
            })
            .collect()
    }
    let mut left = parts(candidate);
    let mut right = parts(current);
    left.resize(3, 0);
    right.resize(3, 0);
    left > right
}

/// Opens a link in the desktop's own browser.
pub fn open_in_browser(url: &str) {
    #[cfg(target_os = "windows")]
    let mut command = {
        let mut command = std::process::Command::new("cmd");
        command.args(["/C", "start", ""]);
        command
    };
    #[cfg(not(target_os = "windows"))]
    let mut command = std::process::Command::new("open");
    let _ = command.arg(url).spawn();
}

#[cfg(test)]
mod tests {
    use super::*;

    const REPLY: &str = r#"{
        "tag_name": "windows-v9.9.9",
        "html_url": "https://github.com/throwin5s/Rustyics/releases/tag/windows-v9.9.9",
        "assets": [
            {"name": "notes.txt", "browser_download_url": "https://example.test/notes.txt"},
            {"name": "Rustyics-Windows-x64.zip", "browser_download_url": "https://example.test/Rustyics-Windows-x64.zip"}
        ]
    }"#;

    #[test]
    fn reads_the_release_the_app_looks_for() {
        let release = newest(REPLY).unwrap().expect("a newer release");
        assert_eq!(release.version, "9.9.9");
        assert_eq!(
            release.download,
            "https://example.test/Rustyics-Windows-x64.zip"
        );
        assert!(!release.installer);
        assert!(release.page.ends_with("windows-v9.9.9"));
    }

    #[test]
    fn the_installer_is_offered_before_the_zip() {
        let reply = r#"{
            "tag_name": "windows-v9.9.9",
            "html_url": "https://example.test/tag",
            "assets": [
                {"name": "Rustyics-Windows-x64.zip", "browser_download_url": "https://example.test/Rustyics-Windows-x64.zip"},
                {"name": "Rustyics-Setup-9.9.9.exe", "browser_download_url": "https://example.test/Rustyics-Setup-9.9.9.exe"}
            ]
        }"#;
        let release = newest(reply).unwrap().unwrap();
        assert!(release.installer);
        assert_eq!(
            release.download,
            "https://example.test/Rustyics-Setup-9.9.9.exe"
        );
    }

    #[test]
    fn a_release_without_the_zip_falls_back_to_its_page() {
        let reply = r#"{"tag_name":"windows-v9.9.9","html_url":"https://example.test/tag","assets":[]}"#;
        let release = newest(reply).unwrap().unwrap();
        assert_eq!(release.download, "https://example.test/tag");
    }

    #[test]
    fn nothing_newer_means_nothing_to_offer() {
        let current = format!(r#"{{"tag_name":"windows-v{CURRENT}","assets":[]}}"#);
        assert!(newest(&current).unwrap().is_none());
        let older = r#"{"tag_name":"windows-v0.0.1","assets":[]}"#;
        assert!(newest(older).unwrap().is_none());
        assert!(newest("{}").unwrap().is_none());
    }

    #[test]
    fn a_reply_that_is_not_json_is_an_error_not_a_crash() {
        assert!(newest("<html>rate limited</html>").is_err());
    }

    /// The one test that uses the real endpoint. Run it with
    /// `cargo test --manifest-path windows/Cargo.toml -- --ignored` after a
    /// release is published: a private or mistyped repository answers here.
    #[test]
    #[ignore = "asks GitHub over the network"]
    fn the_real_endpoint_answers() {
        match check() {
            Ok(None) => {}
            Ok(Some(release)) => {
                assert!(
                    release.version.split('.').all(|part| !part.is_empty()),
                    "odd version {}",
                    release.version
                );
                assert!(release.download.starts_with("https://"));
            }
            Err(message) => panic!("the update check failed: {message}"),
        }
    }

    #[test]
    fn versions_compare_by_number() {
        assert!(is_newer("0.10.0", "0.9.1"));
        assert!(is_newer("1.0.0", "0.9.9"));
        assert!(!is_newer("0.2.0", "0.2.0"));
        assert!(!is_newer("0.2", "0.2.0"));
        assert_eq!(version_of("windows-v0.2.0"), "0.2.0");
        assert_eq!(version_of("v1.2.3"), "1.2.3");
        assert_eq!(version_of(""), "");
    }
}
