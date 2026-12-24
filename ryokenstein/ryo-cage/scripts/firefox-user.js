// Firefox for tests, in a profile of its own: it doesn't fetch, ask or open anything by itself.
user_pref("browser.aboutwelcome.enabled", false);
user_pref("datareporting.policy.dataSubmissionEnabled", false);
user_pref("browser.shell.checkDefaultBrowser", false);
user_pref("browser.startup.homepage_override.mstone", "ignore");
user_pref("trailhead.firstrun.didSeeAboutWelcome", true);
user_pref("full-screen-api.warning.timeout", 0);
user_pref("pointer-lock-api.warning.timeout", 0);
user_pref("termsofuse.bypassNotification", true);
// Newer browser games need it; on Linux Firefox still has it off by itself.
user_pref("dom.webgpu.enabled", true);
// The desktop is dark, so apps are too. Later RyOS tells them itself.
user_pref("ui.systemUsesDarkTheme", 1);
