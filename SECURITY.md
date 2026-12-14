# Security

## Report a security problem

Report a security problem in jugi privately, through GitHub's private vulnerability reporting. Open the **Security** tab of this repository and choose **Report a vulnerability**. Do not open a public issue for it.

## What jugi does that matters for security

jugi runs Claude Code and Codex unattended, at the times that each job's schedule names. Before you add a job, know what its runs can reach and what they leave behind.

- Each run gets your login environment, as [Run environment](docs/reference/files.md#run-environment) describes. jugi starts your shell as a login and interactive shell, takes the environment that the shell has after its startup files ran, and lays the job's `env` on top. The agent can use every token in that environment.
- The agent runs as your user. The job's `permission` and `extraArgs` and the agent's own settings decide what it may do. No person is asked to approve a call while it runs.
- The run's logs keep whatever the agent read and wrote, such as file contents and command output. Once a day, the scheduler's tick deletes the logs of the runs older than the job's `logDays`, 7 days by default. It also deletes the folders of the runs older than `historyDays`, 30 days by default. [Retention](docs/reference/scheduler.md#retention) lists the runs that it keeps longer. jugi creates these files so that only your user can read them. Claude Code and Codex also keep their own [records of each session](docs/reference/files.md#records-that-the-agents-keep), and jugi never deletes those.
- jugi writes a job's extra arguments into `job.json` and into each run's `command.json`, and `ps` shows them to every user of the Mac while the agent runs. Put a secret in the job's `env` instead, as [`extraArgs`](docs/reference/files.md#jobsjob-idjobjson) explains. jugi keeps the values of `env` in `job.json` and creates that file so that only your user can read it.
