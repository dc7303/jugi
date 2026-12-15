<h1><img src="icon/app.svg" width="128" height="128" alt="" align="absmiddle"> jugi</h1>

jugi is a macOS tool that runs Claude Code, Codex, and shell commands on a schedule and shows the state of each job in the menu bar. When an expired login blocks a run, jugi stops running that job, flags it in the menu bar, and posts a notification. After you log in again and a rerun succeeds, the job goes back to its schedule.

jugi is pre-release, so you build it from source. The [user guide](docs/guide.md) shows how to install jugi, add a job, read the menu bar, fix a blocked run, and remove jugi.

## Why "jugi"?

*Jugi* (주기, said "JOO-ghee" with a hard g) is the Korean word for a cycle, the interval at which something comes around again. Koreans use it for the phases of the moon and for a billing period alike. The word is written 週期 in Chinese characters, and Chinese *zhōuqī* and Japanese *shūki* are the same word.

A job that runs every weekday at ten has a jugi. This tool keeps those cycles for your coding agents.

The same two syllables also mean "giving", as in 물 주기, watering a plant. That reading fits as well, because jugi gives work to an agent on a schedule.

## Build and test from source

You need macOS 14 or later. To build jugi, you need Xcode 16 or later, or the Command Line Tools for Xcode 16 or later. To run the tests, you need Xcode 26 or later, because the tests use exit tests, which came with Swift 6.2.

```sh
git clone https://github.com/dc7303/jugi.git
cd jugi
swift build
swift test
```

`swift run jugi --version` prints the version. To start the menu bar app, run `scripts/install.sh`, which builds `Jugi.app`, installs it in `/Applications`, and opens it, or run `swift run JugiMenu` after `swift build`. Only `Jugi.app` posts notifications and can start at login, because macOS offers both only to an app in a bundle. Both are switches in the app's Settings window, which **Settings…** in its menu opens.

## License

jugi is licensed under the [MIT License](LICENSE).
