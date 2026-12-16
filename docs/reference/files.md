# Files

jugi keeps every job and every run as plain files in one folder. This page describes that folder, each file in it, and each field of `job.json` and `run.json`. People may edit these files by hand, and scripts may read them.

## Home folder

The home folder is `$JUGI_HOME`, or `~/.jugi` when `JUGI_HOME` is unset or empty. A relative `JUGI_HOME` is resolved against the current folder. `.`, `..`, repeated slashes, and a trailing slash are removed by their spelling alone, without reading the file system, so a link in the path stays a link. The launchd entry of a home is named after this path, as [Scheduler](scheduler.md#the-launchd-entry) describes.

```
<home>/
  arrangement.json
  jobs/
    <job-id>/
      job.json
      prompt.md
      place.json
  runs/
    <job-id>/
      .lock
      <run-id>/
        run.json
        command.json
        events.jsonl
        stderr.log
        output.log
        precheck.log
        report-schema.json
        <log>.deleted
        logs.deleted
  scheduler/
    .lock
    heartbeat
    retention
    tick.log
    tick.log.old
```

jugi creates folders with mode `0700` and files with mode `0600`. It writes each file under a temporary name in the same folder, `.<name>.<random>.tmp`, and then renames it into place. A reader therefore sees either the old file or the new one, never a partly written file.

Before jugi writes a `job.json` or a `run.json`, it reads the new text back the way a reader would. It refuses to write a value that would not read back, so it never leaves a file that it cannot read.

A command that is killed while it writes leaves its temporary file or folder behind. jugi never reads one as a job, a run, or a file of either. One inside a run folder goes when retention deletes the run's logs or its run folder. Retention lists one in `jobs/`, in a job's folder, or in `scheduler/` for deletion once it is more than a day old, as [Scheduler](scheduler.md#retention) describes. A leftover anywhere else stays until a person deletes it. When two commands change the same job at the same moment, `job.json` ends with what the command that wrote last wrote, and the change of the other command is lost.

A folder under `jobs/` that has no `job.json` is not a job. Folder names under `runs/<job-id>/` that are not run ids are ignored.

`jugi add` writes `job.json` and `prompt.md`, and `place.json` for a job added under a heading, into a folder named `jobs/.<job-id>.<random>.tmp/`, then renames that folder to `jobs/<job-id>/`. A new job therefore appears with all its files or not at all. The form for a new job in the menu bar app adds a job the same way. When two adds of the same id run at once, one rename succeeds, and the other add fails without changing the job.

### Keeping runs on another disk

To keep the runs on another disk, make the home itself a symbolic link to a folder on that disk. A link at the home, or at a folder above it, works with every command, because jugi uses the home's path as it is given.

A link below the home does not work that way. jugi creates and deletes nothing behind a link at `jobs/`, `runs/`, or a folder in them:

- No run starts for a job whose `runs/` or `runs/<job-id>/` is a link, or whose lock file is a link. The run stops with an error that names the link, and `jugi doctor` fails the job.
- `jugi rm` leaves a job with a link at `jobs/`, `jobs/<job-id>/`, `runs/`, `runs/<job-id>/`, or its lock file as it is, and says how to go on, as [Removing a job](#removing-a-job) says.
- Retention skips what lies behind such a link, so the old runs there stay.

So link the whole home, not `runs/`.

A run's error and `jugi doctor` give the commands that undo a link at `runs/` or `runs/<job-id>/`: pause the enabled jobs whose runs it holds, delete the link, put the folder that it leads to in its place, and resume those jobs. The claims of the fire times that ran lie behind the link, so without the pause a tick would run the latest of them again once the link is gone, and that run would create the folder before the move. Resuming arms the jobs again, so no earlier fire time runs, not even one that could not run while the link was there. A person who skips the move keeps those runs where the link led, and jugi no longer lists them. When the link leads to no folder, the fix says so and gives no move.

## Common rules for the JSON files

- Every key is always present, except `logDays` in a `job.json` that an older jugi wrote. A field with no value is `null`, an empty list is `[]`, and an empty object is `{}`.
- Keys appear in the order shown on this page. Each file ends with a newline.
- Times are ISO 8601 in UTC with a `Z` and whole seconds, such as `2026-12-08T09:00:00Z`.
- `schemaVersion` is the version of the file's format. The current version is `1`. jugi refuses a file whose `schemaVersion` is newer than the version it knows, and the error names the file. It does not rewrite that file.
- An invalid file produces an error that names the file and, where it can, the key at fault.

## Job id

A job id is 1 to 63 characters. It uses lowercase letters, digits, and hyphens, and it starts with a letter or a digit, such as `daily-report`. The id names the job's folders under `jobs/` and `runs/`.

## jobs/&lt;job-id&gt;/job.json

```json
{
  "schemaVersion": 1,
  "id": "daily-report",
  "name": "Daily report",
  "enabled": true,
  "schedule": "0 10 * * 1-5",
  "agent": "claude",
  "model": null,
  "effort": null,
  "cwd": "/path/to/project",
  "env": {},
  "permission": null,
  "extraArgs": [],
  "precheck": null,
  "timeoutMinutes": 60,
  "catchUpMinutes": 720,
  "historyDays": 30,
  "logDays": 7,
  "armedAt": "2026-12-08T09:00:00Z"
}
```

| Field | Type | Default | Meaning |
| --- | --- | --- | --- |
| `schemaVersion` | integer | `1` | Version of this file's format. |
| `id` | string | none, given to `jugi add` | The job id. It must match the name of the folder that holds the file. |
| `name` | string | the id | Name shown for the job. It is not empty. `jugi add` uses the id when the name it is given is empty. |
| `enabled` | boolean | `true` | `false` while the job is paused. A paused job does not run at its scheduled times. |
| `schedule` | string | none, given to `jugi add` | When the job runs, as a cron expression in the Mac's local time. See [Schedule](#schedule). |
| `agent` | string | `"claude"` | Agent that runs the job: `claude` or `codex`. `command` makes a command job, which runs the shell command in `prompt.md` and no agent. A command job takes no `model`, `effort`, `permission`, or `extraArgs`, and jugi refuses a file that gives it one. A job keeps its kind: an edit cannot turn a command job into an agent job, or an agent job into a command job. |
| `model` | string or null | `null` | Model passed to the agent. `null` leaves the agent's own default. |
| `effort` | string or null | `null` | Effort level passed to the agent. `null` leaves the agent's own default. |
| `cwd` | string | the folder `jugi add` ran in | Absolute path of the folder the agent or the command works in. |
| `env` | object of strings | `{}` | Environment variables set for each run. A name uses letters, digits, and underscores, and does not start with a digit. Names are written in sorted order. |
| `permission` | string or null | `null` | Passed to Claude Code as its permission mode, `--permission-mode`: `acceptEdits`, `auto`, `bypassPermissions`, `manual`, `dontAsk`, or `plan`. In `manual`, nobody can approve a call in a scheduled run, so Claude Code denies a call that needs approval, such as a shell command that creates a file in the working folder. Passed to Codex as its sandbox mode, `--sandbox`: `read-only`, `workspace-write`, or `danger-full-access`. Codex's sandbox blocks the network and every write in `read-only`. In `workspace-write`, it lets Codex write files in the job's working folder but not in its `.git` folder, and it blocks the network unless Codex's setting `sandbox_workspace_write.network_access` is true. Codex's own configuration file can set it, and so can `-c` in `extraArgs`, with the key `sandbox_workspace_write.network_access=true` or with the inline table `sandbox_workspace_write={network_access=true}`. `danger-full-access` runs commands without the sandbox. `null` leaves the agent's own setting. |
| `extraArgs` | list of strings | `[]` | Extra arguments passed to the agent, in order. jugi writes them into this file and into each run's `command.json`, and `ps` shows them to every user of the Mac while the agent runs. When the job sets the Codex sandbox mode here, the `fix` of a block on `Codex sandbox` can repeat them in `run.json`. Put a secret, such as a token, in `env` instead. jugi gives the agent the values of `env` in its environment, not in its arguments, and `command.json` names those variables without their values. `jugi edit --extra-arg` replaces the whole list, and `jugi edit --add-extra-arg` adds to its end. For Codex, `-c` with `sandbox_workspace_write.network_access=true` or with `sandbox_workspace_write={network_access=true}` allows the network in `workspace-write`, as Codex's own configuration file can, and `--add-dir` and a folder, or `-c` with the folder in `sandbox_workspace_write.writable_roots`, let Codex write in that folder too. Codex reads no option after `--`, which ends its options, and takes the word after it as the prompt. Codex refuses to start when its sandbox mode is set twice, so `jugi add` and `jugi edit` refuse a Codex job that sets it twice before any `--`: with `permission`, which jugi passes as `-s`, and with `-s` or `--sandbox` here, with two of those here, with `--approve-for-me` beside one of them or beside `--dangerously-bypass-approvals-and-sandbox`, or with one flag twice. The error names both settings and says which to keep. Codex takes `--dangerously-bypass-approvals-and-sandbox` beside a mode, and the flag wins. |
| `precheck` | string or null | `null` | Shell command run before the agent or the command starts. When it fails, neither starts and the run ends as blocked with reason `precheck`. |
| `timeoutMinutes` | integer, at least 1 | `60` | A run that lasts longer than this many minutes is stopped and ends as `timedOut`. The macOS timer that jugi waits with takes at most 2,147,483,647 seconds, about 68 years, so a value above 35,791,394 runs with that limit. |
| `catchUpMinutes` | integer, at least 1 | `720` | A fire time missed while the Mac was asleep or off still runs if it is at most this many minutes late. Only the most recent missed fire time runs. |
| `historyDays` | integer, at least 1 | `30` | Run records older than this many days are deleted. |
| `logDays` | integer, at least 1 | `7` | The logs of a run older than both this many days and `catchUpMinutes` are deleted, and its `run.json` stays for `historyDays`, as [Logs that retention deleted](#logs-that-retention-deleted) says. A value above `historyDays` keeps the logs as long as the run folder. A `job.json` that an older jugi wrote has no `logDays`, and its runs keep their logs for 7 days. |
| `armedAt` | time | the time of `jugi add` | When the job was created, paused, or resumed, or when an edit changed the times its schedule fires. A fire time at or before it never runs, and a run that ended at or before it does not count toward the job's status. |

jugi trims spaces and line breaks at both ends of `name`, `model`, `effort`, and `permission`. It stores an empty `model`, `effort`, `permission`, or `precheck` as `null`.

A pause moves `armedAt` as a resume does, so a block from before the pause stops counting. A run that ends blocked after the pause, such as one that a person starts while the job is paused, counts. An edit moves `armedAt` only when the new schedule fires at different times. A schedule written another way that fires at the same times, such as `0 08 * * *` in place of `0 8 * * *`, leaves it where it was.

## jobs/&lt;job-id&gt;/prompt.md

The prompt given to the agent, as UTF-8 text, exactly as it was given. It is not empty and not only whitespace. A command job keeps its shell command here instead.

## jobs/&lt;job-id&gt;/place.json

```json
{
  "heading": "0f6e2c1a-9b7d-4e53-8a41-6c2d5e9f3b70"
}
```

The heading of the menu bar panel that a new job asks to show under. `jugi add --heading` writes it, and so does the menu bar app's form for a new job when its **Heading** field names a heading. Each writes it with the job's other files, as [Home folder](#home-folder) says. A job added without a heading has no such file, and nothing changes the file afterwards. It has no `schemaVersion`.

| Field | Type | Meaning |
| --- | --- | --- |
| `heading` | string | The `id` of a heading in [arrangement.json](#arrangementjson). |

The file matters only while the arrangement does not hold the job, which is from the moment the job appears until the person next changes the arrangement in the panel. During that time the panel shows the job after the last job under that heading. When the arrangement has no heading with that `id`, or the file cannot be read, the panel shows the job where it shows a new job without the file, after the last job under no heading. The next change keeps the job where it shows, and from then on the file changes nothing. `jugi rm` deletes it with the rest of the job's folder.

## arrangement.json

How the person arranged the menu bar panel: the order of the jobs, and the headings with the jobs under each. The menu bar app is the only program that writes it. It writes the whole file at each change that the person makes in the panel, such as dragging a row or adding a heading. `jugi add --heading` reads it to find the heading that has the name it was given, and no other command reads it, so the order and the headings change nothing in what `jugi list` and `jugi show` print. With no file, the panel shows the automatic order and has no headings. It has no `schemaVersion`. [Order and headings](menubar.md#order-and-headings) shows the file, its keys, and how the app reads it.

## runs/&lt;job-id&gt;/.lock

An empty file. A run holds an advisory write lock on the whole file for its whole life, taken with `fcntl(F_SETLK)`. Readers ask who holds it with `fcntl(F_GETLK)` and never take it. The lock belongs to the process that took it, so the kernel frees it when that process exits, however it exits.

POSIX record locks have one trap for code that takes this lock. Closing any file descriptor of the lock file releases every lock the process holds on it, so a process that holds the lock must not open and close the file again.

A run and `jugi rm` open the lock file from the home down. They open each folder on the way without following a symbolic link, and they open the lock file with `O_NOFOLLOW`, which creates it when it is missing. `jugi rm` creates `runs/` and `runs/<job-id>/` the same way when they are missing, as a run's claim does in step 2 below. So taking the lock creates nothing behind a link, also when a link takes the place of a folder on the way meanwhile. A link at the lock file is an error that names it and says to delete it with `rm`. The home itself may be a link, or lie behind one.

`jugi rm` deletes the lock file while it holds the lock. A process that opened the file before that can still lock it once `jugi rm` lets go, but no reader sees that lock, because readers open the file by its path. So after taking the lock, a process checks that the path still names the file it locked, by device and inode, and a link at the path does not. When it does not, the process closes the file and takes the lock again.

## Run ids and run folders

A run id starts with a UTC time written as `yyyyMMddTHHmmssZ`, then a hyphen and a suffix of lowercase letters or digits. Sorting run ids sorts runs by time. It also sorts the runs that status counts in the order in which they ran, which step 5 below makes sure of.

| Trigger | Time in the id | Suffix | Example |
| --- | --- | --- | --- |
| Scheduled | The fire time | `s` | `20261208T010000Z-s` |
| Manual | The start time | four random lowercase letters or digits | `20261208T013015Z-k3v9` |

A scheduled run id depends only on the fire time. Two attempts to start the same fire time get the same id.

A run goes through these steps, whether a person starts it with `jugi run` or the scheduler starts it:

1. It loads the job and its prompt. A scheduled run of a paused job, or of a job that was armed at or after the run's fire time, stops here and writes nothing, because the scheduler would not start that fire time. It says which of the two stopped it. When the job does not exist, or `jugi rm` removes it while the run reads it, the run says that there is no such job and stops with exit code 3.
2. It creates its folder `runs/<job-id>/<run-id>/`. Creating the folder is the claim. When the folder already exists, another attempt already claimed that run, and this attempt stops. When creating the folder fails and the job no longer exists, `jugi rm` was deleting the runs folder, and the run says that the job was removed and stops with exit code 3, as in step 4. The run creates its folder, and `runs/` and `runs/<job-id>/` when they are missing, from the home down through folders that it opens without following a symbolic link, so it creates nothing behind a link. When `runs/` or `runs/<job-id>/` is a link, the run stops with an error that names the link and gives the commands that undo it, as [Keeping runs on another disk](#keeping-runs-on-another-disk) says. A link that takes the place of one of them during steps 2 and 3 gets nothing created behind it either, and a run that meets it stops with an error. To keep the runs on another disk, link the whole home, as [Keeping runs on another disk](#keeping-runs-on-another-disk) says.
3. It takes the job lock. When another run holds the lock, it writes `run.json` with the outcome `skipped`, reason `overlap`, and stops. A link at the lock file stops the run with an error that names the link, as [runs/<job-id>/.lock](#runsjob-idlock) says.
4. It loads the job again, because `jugi rm` may have removed it since step 1. When the job is gone, the run deletes what it created and stops. It makes the same check when it could not take the lock in step 3, before it writes anything. See [Removing a job](#removing-a-job).
5. A scheduled run checks its fire time again, because the job and its runs may have changed since the tick found the time due. The checks go in this order, and the first that applies decides:
   - When step 1 would now stop the run, because a person paused the job, resumed it, or changed its schedule since, the run deletes its folder and stops.
   - When a newer run of the job that is not `skipped` exists, the run writes `run.json` with the outcome `skipped`, reason `stale`, and stops. A scheduled run's id carries its fire time, so a manual run that started later sorts after it, and running now would hide that newer run from the status.
   - When the newest run that is not `skipped` ended at or after the fire time, that run was going at the fire time, and the tick could not see how it ended. The run writes `run.json` with the outcome `skipped`, reason `overlap`, and stops. A run with no outcome counts as ending when it started, as in [Status](#status). The run does the same when that newest run ended `blocked` after `armedAt`, because the job needs attention.

   A manual run instead makes sure that its id sorts after every run that status counts, because status takes the run whose id sorts last as the newest. Its id can sort before such a run when both claimed in the same second, since then only the random suffixes decide, or when the other run claimed and ran to its end while this run was between steps 2 and 3. Then the run waits for the next second while the clock is still in the other run's second, deletes its folder, and claims a new one with the current time. Every other run counts here, unless it has no `run.json` or its outcome is `skipped`. A `run.json` that cannot be read counts too. There is no wait and no new claim for a run whose second is still ahead of the clock, as after the clock was set back.
6. When the clock is still in the second in which the job was armed, the run waits for the next second, because status ignores a run that ended in that second. The wait is at most a second, and there is none when `armedAt` is further ahead of the clock. Then the run writes `run.json` with no outcome.
7. It reads the run environment, finds the agent, checks the agent's login, runs the precheck, and starts the agent. See [Running the agent](#running-the-agent). A failure in this step is the run's outcome.
8. It writes `run.json` with the outcome, and only then lets go of the job lock. A run that ended `blocked` first reads the job again, because a person may have paused it, resumed it, or changed its schedule while it ran, and waits as in step 6 when the clock is still in the second in which the job was armed. When `job.json` is gone or cannot be read then, the run uses the job that it read in step 4, so it still records its block. A person who pauses or resumes the job or changes its schedule between that read and the write, in the same second, still makes status ignore the block. A run that ends another way does not wait, because only a block makes the job wait for a person. When it ends in the second in which the job was armed, status ignores it, as it ignores a run that ended before the job was armed. A fire time in the next second still runs.

When jugi itself cannot go on after step 2 and before step 6 writes `run.json`, it deletes the run's folder before it stops, so it leaves nothing behind. A scheduled run that cannot read an older run's `run.json` in step 5 is one case: it exits `1` with an error that names that file, and each later attempt stops the same way until the file is fixed or removed.

A run folder without `run.json` is a claim that never started. Status ignores it, and `jugi show` lists it as claimed but never started. A `run.json` without an outcome exists only while its run holds the lock, or after its run died.

## Removing a job

`jugi rm` takes the job lock and holds it while it deletes, so it refuses a job that has a run going, and says to stop the run with `jugi stop` first, as [Stopping a run](#stopping-a-run) describes. It deletes in this order:

1. `job.json`, so that no new run can load the job.
2. The rest of `jobs/<job-id>/`.
3. Each run folder under `runs/<job-id>/`.
4. The lock file, and then the `runs/<job-id>/` folder.

`jugi rm` creates and deletes nothing outside the home. It opens each folder below the home without following a symbolic link, and it deletes each entry by name in its folder, as [retention](scheduler.md#retention) does. It takes the job lock the same way, as a run does. A link inside the job's folders, such as a run folder that is a link, is deleted itself, and what it points to stays. When `jobs/`, `jobs/<job-id>/`, `runs/`, `runs/<job-id>/`, or the lock file is a link, `jugi rm` changes nothing, not even behind the link, and stops with an error that names the link. For a link at `jobs/<job-id>/`, `runs/<job-id>/`, or the lock file, the error says to delete the link with `rm`, then to run `jugi rm` again. For a link at `runs/<job-id>/` of an enabled job, it says to pause the job first, because a tick would run the latest fire time again once the link is gone, as [Keeping runs on another disk](#keeping-runs-on-another-disk) says. For a link at `jobs/` or `runs/`, which the other jobs use too, it says to remove the job's folders by hand once no run of the job is going, which `jugi show` tells, because `rm -r` would delete the folder of a run that is still going. A link that takes the place of one of these while `jugi rm` works gets nothing created or deleted behind it. When `jugi rm` meets that link, it stops with an error that names the link and gives the same fix. When the link is gone again by the time `jugi rm` looks for it, the error says to run `jugi rm` again to remove what is left, or gives only the system's words, such as `Not a directory`. For a job that does not exist, nothing is left to remove, so `jugi rm` says that there is no such job, whatever link lies on the way.

A run that loaded the job before `jugi rm` deleted `job.json` can still claim a run folder after `jugi rm` finished, and taking the lock creates the lock file again. So a run checks that the job still exists once it holds the lock, and also when it could not take the lock, whether another process held it or a file-system error stopped it. When the job is gone, the run deletes what it created and nothing else, in this order:

1. Its run folder.
2. The lock file, only while the run holds the lock.
3. `runs/<job-id>/`, only when that folder is empty.

It never deletes anything under `jobs/`, so a job added again under the same id keeps its definition, and another run's folder stays. The run then stops with exit code 3, and a `jugi rm` that finished stays finished. When the run cannot delete one of these, it stops with an error that names the file.

A run that claims while `jugi rm` is still deleting finds the job gone in the same way. So after it deletes the lock file, `jugi rm` waits up to 2 seconds for `runs/<job-id>/` to go. Each time it takes the lock while `job.json` is still missing, it deletes what the folder holds, then the lock file and the folder. It deletes nothing while a run holds the lock, and a job added again under the same id keeps its runs from then on. When files are still there after 2 seconds, `jugi rm` stops with an error that says new files appeared while it was removing the job, and running it again removes what is left. After `jugi rm` stops with an error for another reason, running it again removes what is left, once the cause of the error is gone.

Of two `jugi rm` of a job that start together, the one that reaches the lock second, while the other holds it or after, finds the job gone and says that there is no such job, as a later `jugi rm` does. A removal deletes `job.json` and then the job folder right after it takes the lock, so a lock that stays held while the job folder stays belongs to a run, and `jugi rm` refuses when that lasts 250 milliseconds. So when a person deletes `job.json` by hand while a run holds the lock, `jugi rm` says that the job is running.

A job folder without `job.json`, such as one that a removal left when it stopped halfway, is not a job: `jugi list`, `jugi show`, and `jugi edit` do not find it. `jugi add` with its id stops with an error that names the folder and points to `jugi rm`, which removes the folder and says that it removed what was left of the job. While a run holds the job lock, `jugi add` says instead that the job is running, as `jugi rm` does. `jugi add` does not delete the folder itself, because it takes no lock, so it could delete a job that another `jugi add` put in place meanwhile.

## Stopping a run

`jugi stop` and **Stop run** in the menu bar app stop a run with the same steps, and store nothing new. The run ends as `jugi run` ends on SIGTERM, `failed` with the message `interrupted`, and its folder stays the claim of its fire time, so catch-up does not run that time again. The job's next fire time runs as usual.

1. When the job's [status](#status) is not running, there is nothing to stop, and `jugi stop` says so and exits with 0.
2. The process that holds the job lock gets SIGTERM only when it is the run's `jugi run`: the run's `pid` names it, it started from an executable named `jugi`, and it started by the second of the run's `startedAt`, so a process that got the pid after the run's process ended does not pass. The name is the one that the process started with, so a run that started before Jugi.app was installed again also passes, although the install deleted the `jugi` that it runs. While the holder is another process, such as a run that took the lock and has not written `run.json` yet, or `jugi rm`, the stop looks again for up to 3 seconds, and then stops with an error that names the process.
3. It sends SIGTERM to that process alone, never to a process group, and never SIGKILL. `jugi run` stops the agent or the command as [The agent](#the-agent) says, and records the run.
4. It waits until that process lets go of the job lock, for up to 15 seconds: the 5 seconds that `jugi run` gives the agent or the command before SIGKILL, and 10 more for the run to record how it ended. When the lock is still held then, the stop says so, and `jugi stop` exits with 1.

A run whose agent or command has already ended when the SIGTERM comes keeps the outcome that it records, and `jugi stop` prints that outcome.

## runs/&lt;job-id&gt;/&lt;run-id&gt;/run.json

```json
{
  "schemaVersion": 1,
  "id": "20261208T010000Z-s",
  "jobId": "daily-report",
  "trigger": "scheduled",
  "scheduledFor": "2026-12-08T01:00:00Z",
  "startedAt": "2026-12-08T01:00:04Z",
  "endedAt": "2026-12-08T01:03:10Z",
  "pid": null,
  "outcome": {"kind": "blocked", "reason": "authentication", "on": "GitHub CLI", "detail": "gh asked for gh auth login", "fix": null},
  "agent": "claude",
  "model": null,
  "effort": null,
  "sessionId": null,
  "costUSD": 0.0712,
  "tokens": {"input": 18, "cacheRead": 61022, "cacheWrite": 9841, "output": 734, "reasoning": null}
}
```

| Field | Type | Default | Meaning |
| --- | --- | --- | --- |
| `schemaVersion` | integer | `1` | Version of this file's format. |
| `id` | string | none | The run id. It must match the name of the folder that holds the file. |
| `jobId` | string | none | The job id. It must match the folder under `runs/`. |
| `trigger` | string | none | `scheduled` for a run started at a fire time, `manual` for a run a person started. |
| `scheduledFor` | time or null | none | The fire time of a scheduled run. `null` for a manual run. |
| `startedAt` | time | none | When the run started. |
| `endedAt` | time or null | `null` | When the run ended. `null` while the run is going. |
| `pid` | integer or null | `null` | Process id recorded by the run. |
| `outcome` | object or null | `null` | How the run ended. `null` while the run is going. See [Outcome](#outcome). |
| `agent` | string | none | Agent that ran: `claude` or `codex`, or `command` for a run of a command job, whose `model`, `effort`, `sessionId`, `costUSD`, and `tokens` are `null`. |
| `model` | string or null | `null` | Model the run used. `null` when the agent's default was used. |
| `effort` | string or null | `null` | Effort level the run used. `null` when the agent's default was used. |
| `sessionId` | string or null | `null` | The agent's session id, which reopens the run's conversation. `null` when the agent reported none. |
| `costUSD` | number or null | `null` | Cost the agent reported, in US dollars. `null` when it reported none. jugi writes a cost that is not a finite number as `null`. |
| `tokens` | object or null | `null` | Tokens of the run's model calls that the agent counted. `null` when it reported none. See [Tokens](#tokens). |

`endedAt` and `outcome` are both `null` or both set.

### Tokens

`tokens` has five keys, each a whole number of at least 0. They mean the same for both agents.

| Key | Meaning |
| --- | --- |
| `input` | Input tokens that were neither read from the agent's prompt cache nor written to it. |
| `cacheRead` | Input tokens read from the prompt cache. |
| `cacheWrite` | Input tokens written to the prompt cache. |
| `output` | Output tokens, reasoning included. |
| `reasoning` | The reasoning tokens among `output`, or `null` when the agent did not count them apart. |

No token counts in two of `input`, `cacheRead`, `cacheWrite`, and `output`, so their sum is every token of the model calls that the agent counted. For Claude Code, those are every model call of the run, subagents included. For Codex, they are the calls of the run's own thread, without the agents that Codex spawns. jugi works out no price from them.

- Claude Code: jugi adds up, over the models in `modelUsage` of the last `result` event, `inputTokens`, `cacheReadInputTokens`, `cacheCreationInputTokens`, `outputTokens`, and `thinkingTokens`. These count the same calls as `total_cost_usd`, those of subagents among them, while the event's `usage` counts the calls of the main loop alone. A run prints more than one `result` when a background task's notification starts another turn, and each `result` counts the run so far, so the last one holds the whole run. Claude Code counts the tokens read from its cache and written to it apart from `inputTokens`, and the thinking tokens inside `outputTokens`. When a model has no `thinkingTokens`, `reasoning` is `null`.
- Codex: jugi reads the `usage` of the last `turn.completed` event. Each such event holds what the run's own thread used so far, not what its turn used, so the last one holds every call of that thread. It leaves out the agents that Codex spawns, which its `multi_agent` feature lets it do, on by default in Codex 0.174.0. Each of them runs in a thread of its own, which keeps its own totals, and `codex exec` reads the token counts of its own thread alone. Codex counts the tokens read from its cache, `cached_input_tokens`, and those written to it, `cache_write_input_tokens`, inside `input_tokens`, so `input` is `input_tokens` less both. `reasoning` is `reasoning_output_tokens`, which Codex counts inside `output_tokens`. A Codex that writes no `cache_write_input_tokens` counts none written.

`tokens` is `null` when the agent never started, when it stopped before the event that holds them, when that event counts 0 tokens in all, and in a file written before jugi recorded tokens, which has no such key. Every model call reads and writes tokens, so counts of 0 mean that no count reached the event, as when `codex exec` writes zeros because no token count reached it before its turn completed. A Codex turn that fails writes no `turn.completed`, so a run whose turn failed has the tokens of the turns before it, or none.

## Outcome

`outcome.kind` says how a run ended. Each kind has its own other keys, always present.

| `kind` | Other keys | Meaning |
| --- | --- | --- |
| `succeeded` | `summary` (string) | The run finished. `summary` is a short account of what it did. An agent that ends with exit code 0 and an empty last message that is not a report gets the summary `claude ended without a final message.` or `codex ended without a final message.`, and a completed report with an empty summary gets `The agent said that it was done but did not say what it did.` A command job's run is described under [output.log](#runsjob-idrun-idoutputlog). |
| `blocked` | `reason` (string), `on` (string), `detail` (string), `fix` (string or null) | Something that needs a person stopped the run. `reason` is `authentication`, `permission`, `precheck`, or `other`. `on` names the platform or tool that blocked it, such as `GitHub CLI`. `detail` says what happened. `fix` says what to change, and names the job by its id. jugi writes it, never the agent, and it is `null` when jugi does not know what to change. A file written before `fix` existed has no such key and reads as `null`. |
| `failed` | `exitCode` (integer or null), `message` (string) | The run failed for another reason. `exitCode` is the exit code of the agent or the command, or `null` when there is none. `message` is `interrupted` when `jugi run` got SIGINT, SIGTERM, or SIGHUP, such as the SIGTERM of `jugi stop`. |
| `timedOut` | none | The run lasted longer than `timeoutMinutes` and was stopped. |
| `skipped` | `reason` (string) | The run did not start. `reason` is `overlap` when an earlier run of the job still held the lock or, for a scheduled run, was going at its fire time, or `stale` when the run was scheduled and a newer run of the job had already run. |

A run blocked before the agent starts has one of these:

- reason `authentication` on the agent's name, `Claude Code` or `Codex`, when the login check says the agent is not logged in. The reason already says that it is a login. An earlier build of jugi named the login there, `Claude Code login` or `Codex login`. jugi reads such a block in a `run.json` as on the agent's name, so every command prints it as it prints a new one, and it leaves the file as it is. `fix` says how to log in: `Log in with claude auth login, or run claude and use /login.` or `Log in with codex login.`
- reason `precheck` when the precheck exits with another code than 0 or does not finish in time. `on` is the precheck command, and `detail` is the last line it printed that is not blank. jugi reads that line from the end of `precheck.log` and keeps at most its last 64 KiB, so a precheck that printed a lot costs little memory. When the precheck printed nothing, `detail` says how it ended, and when it ran out of time, `detail` says so.

`on` is at most 80 characters, with each run of spaces and line breaks made one space.

Every text of an outcome is plain text, whoever wrote it. jugi removes whole ANSI escape sequences, so that coloured output reads as plain text, and drops a carriage return before a newline. It replaces every other control character except newline and tab, a carriage return that no newline follows, an escape sequence that is cut off, and the characters that change the direction of text with U+FFFD. It does this when it records an outcome and when it reads one, so a file written before this rule or edited by hand is cleaned too.

Every command that jugi prints for a person to run, in a `fix` or in any other message, gives each path and value in a form that sh, bash, and zsh read back as it is: a value with a character other than an ASCII letter or digit or one of `@%+=:,./_-` is in single quotes, and so is a value that starts with `=`, which zsh reads as the path of a program, as it reads `=ls` as `/bin/ls`, or that holds `==` or `:=`, after which zsh does the same when its option `MAGIC_EQUAL_SUBST` is set. So a `chmod` or `rm` that jugi gives for a home whose path holds a space, a quote, or a `$` works when pasted. A value of `--extra-arg` or `--add-extra-arg` follows the option's `=`, so that a value that starts with `-` stays a value. An empty value, `''`, and a value that starts with a mark that joins the character before it, such as a combining accent, are words of their own instead, because jugi's parser takes `--extra-arg=` as the option alone and finds no `=` that such a mark joins. A value that the cleaning above would change, such as one with an escape sequence or a direction mark, gets no command, because the command that jugi printed would change the job when pasted. The `fix` then says in words what to change.

A blocked report in the agent's last result blocks the run, whatever else the report lacks and however the agent ends after writing it, unless the agent marks that result as an error. A missing reason becomes `other`, a missing platform becomes `unknown`, and a missing or empty summary becomes the detail `The agent said that it was blocked but did not say why.`

## runs/&lt;job-id&gt;/&lt;run-id&gt;/command.json

What the run started. jugi writes it just before it starts the agent or the command, so a run folder without it, and without the `command.json.deleted` that [retention](#logs-that-retention-deleted) leaves in its place, is a run whose agent or command never started. For a command job, `executable` is `/bin/sh`, and `arguments` are `-c` and the command.

```json
{
  "schemaVersion": 1,
  "executable": "/path/to/bin/claude",
  "arguments": ["-p", "--output-format", "stream-json", "--verbose", "--model", "haiku", "--append-system-prompt", "<instruction>", "--json-schema", "<schema>"],
  "cwd": "/path/to/project",
  "jobEnv": ["GH_CONFIG_DIR"],
  "shell": "/bin/zsh -l -i"
}
```

| Field | Type | Meaning |
| --- | --- | --- |
| `schemaVersion` | integer | Version of this file's format. |
| `executable` | string | Absolute path of the program the run started, found on the `PATH` of the run environment. |
| `arguments` | list of strings | The arguments after the executable, in order. The job's `extraArgs` come last, so a secret in them stays in this file until retention deletes the run's logs. A secret belongs in the job's `env`, whose values this file never holds. |
| `cwd` | string | The folder the agent or the command started in: the job's `cwd`. |
| `jobEnv` | list of strings | Names of the job's `env` variables, sorted. The values are never written to this file. |
| `shell` | string | How the shell that supplied the run environment was started: `<shell> -l -i`, or `<shell> -l` when that failed. |

## runs/&lt;job-id&gt;/&lt;run-id&gt;/events.jsonl

The agent's standard output, written by the agent as it runs. Claude Code writes one JSON event per line. jugi reads the first `system` event with subtype `init` for the session id and for the MCP servers whose status is `needs-auth`, the tool calls in `assistant` events, the `system` events with subtype `permission_denied` and the failed tool results in `user` events, and the last `result` event for the outcome, the session id, the cost, the [tokens](#tokens), and the calls that Claude Code's own permission rules denied, which it lists as `permission_denials`. `jugi logs` shows the agent's text, one line per tool call, and the result, each cleaned as an outcome is, and `jugi logs --raw` prints the file unchanged.

A blocked report that names an MCP server whose status is `needs-auth` gets a `fix` that says how to log in to it, because such a server offers the agent no tools to call: `claude mcp login <server>` in the job's working folder, or `/mcp` in `claude` there. A block with reason `permission` that the calls Claude Code denied in the agent's last turn caused, as the paragraph on Claude Code's permission rules below says, gets their rule as well, because a login would not let those calls run: its `fix` says how to log in, then gives the rule, each in a sentence of its own. The rule's sentence then starts with `To allow the denied call`, or `calls` when it adds more than one rule, in place of the `To allow it` of a rule alone, which after a login would read as the server. A report names more than one platform when it joins their names with `and`, a comma, `/`, `&`, `+`, or `;`, and a note in parentheses belongs to the platform before it. A note ends at its closing parenthesis, so a platform after it is not part of it, or at the end of the report's name when the name ends first, as a name that was cut short may. A platform names a server when its own words, outside its notes, are all words of the server's name, or the server's words are all among them, apart from words that any such name may have: `plugin`, `claude`, `ai`, `MCP`, `server`, `servers`, `connector`, `connectors`, `tool`, `tools`, `the`, `integration`, `workspace`, `account`, and the `s` of a possessive such as `Linear's`. So `Linear MCP`, `Linear workspace`, `The Linear integration`, `Linear's MCP server`, and `Linear needs login` name `plugin:linear:linear`, `Gmail` and `Gmail account` name `claude.ai Gmail`, `Calendar` names `claude.ai Google Calendar`, `Google` names each server whose name has `Google`, and `Linear and Gmail` names both of the first two. `Google Drive` does not name `claude.ai Google Calendar`, and `GitLab` does not name `github`. A note does not change the server that its platform's own words name, so `Linear (token expired)`, `Linear (401 Unauthorized)`, and `Linear MCP server (needs authentication)` name `plugin:linear:linear` too, except in two cases, in which the platform names no server: the note holds every word of the name of a program that the agent ran in its last turn, as `GitHub (git push)` does after `git push origin main`; or the note says that the agent reached the platform another way, with one of the words `CLI`, `API`, `SDK`, `webhook`, and `URL` or their plurals, or with a URL such as `https://linear.app`, as `GitHub (gh CLI)` and `Slack (webhook URL)` do. A platform whose own words do either names no server, and neither does anything in its note, so `GitHub CLI`, `GitHub API`, `github.com API`, `gh CLI (GitHub)`, and `Gmail API` name none, and neither does `git push (GitHub)` after `git push origin main`. The arguments of a command do not count, so after `which linear` or `gh auth status`, `Linear (login required)` and `Notion (auth expired)` still name their servers, and after `git push origin main`, so does `GitHub (push access denied)`, though logging in to `github` changes nothing that stopped git. The programs of a shell command are those that bash runs for it, bash's own commands such as `cd` among them, each by the last part of its path. The program of a simple command is its first word that is not an assignment such as `FOO=1`, a redirection such as `>`, `>>`, `<`, `2>`, `&>`, `>|`, `2>&1`, or `<<<` with its target, or a reserved word: `if`, `then`, `elif`, `else`, `fi`, `while`, `until`, `do`, `done`, `case`, `esac`, `!`, `{`, `}`, and `time` with its `-p`. The variable and the `in` list of `for` and `select`, the word and the patterns of `case`, a condition in `[[ ]]`, arithmetic in `(( ))`, and the name of a function run nothing. Neither do the text in single quotes, in double quotes, and in `$'...'`, the lines of a here-document, such as the message that `git commit` gets from `cat <<'EOF'`, and a comment, from a `#` that starts a word to the end of its line. A here-document ends at the first line after it that is exactly its end word, after the tabs at the start of the line for `<<-`, whether its end word has quotes or not, and the here-documents of one line follow each other. A backslash before a line break joins the two lines. The commands of `$(...)`, backquotes, `<(...)`, and `>(...)` count wherever bash runs them: outside quotes, in double quotes, and in a here-document whose end word has no quotes. jugi does not read these as bash does: it leaves out a program whose name bash expands, as `$EDITOR`, though not one whose folder bash expands, as `"$HOME/bin/tool"`; of a command that another program runs, as with `sudo`, `env`, `xargs`, `timeout`, `exec`, `eval`, and `bash -c`, it counts only the outer program; the call of a function or an alias counts as a program by its name; it counts the programs of every branch, such as both sides of `||` and the commands of each pattern of `case`, and those of a function that the command does not call, since only running the command shows which run; it counts the programs before the error in a command that bash cannot read and so does not run, such as one with a quote that is not closed; it reads `((` and `$((` as arithmetic where bash finds subshells; it reads bash 4's `coproc` and `{name}>` as words; and it reads nested parts only to a depth far past what agents write, 15 substitutions at most, and at a part nested deeper it reads nothing more of the command, later lines included, or, when that part is inside backquotes or a here-document, nothing more of the innermost of them. A program whose words are all words that any name may have, such as the `claude` of `claude mcp list`, counts as none. A list in a note names a platform with each of its items, by the same rules, so `Workspace (Gmail, Calendar)` names `claude.ai Gmail` and `claude.ai Google Calendar`. The name of a server's tool, such as `mcp__plugin_linear_linear__create_issue`, names the server between its first two `__`. A server whose name jugi does not print, as the rule above says, gets only `/mcp`. A report that names no such server gets nothing about MCP servers.

A Claude Code result that is an error and says that Claude Code is not logged in, or that has API status 401, blocks the run with reason `authentication` on `Claude Code`. The detail is the result's text, or `claude ended because its login failed.` when the result has none, and `fix` is `Log in with claude auth login, or run claude and use /login.`, the same as for the login check before the run.

A blocked report with reason `permission` goes on `Claude Code permissions`, whatever platform the agent named, when Claude Code's rules denied a call of the agent's last turn before the report and no other call of that turn failed for another reason. A turn is one assistant message, which Claude Code writes as one event per call with the message's `id`; an event without an `id` is a turn of its own. A call was denied when a `permission_denied` event or the result's `permission_denials` names its `tool_use_id`. The agent stops at the failure that it cannot get past and reports it, so its last turn holds the calls that the report is about. A call that was denied earlier, after which the agent went on, did not stop it. The agent sends the calls of a turn together, often a call and a check of what that call makes, such as `touch notes.txt` and `ls -l notes.txt`, so when Claude Code denies the call, the check fails because of the denial. A call of the last turn that failed counts as failing because of the denial when it names a word that a denied call of that turn names: a word of a shell command other than the program of each of its commands and an option, or the path or address that another tool takes, each path also by its last part. A word or last part without a letter or digit names nothing, such as `.` or the `*` of `tests/*`. A check may spell a file's name another way: a word with `*`, `?`, or `[` names each word that it matches as a pattern of the shell, as `ls notes*` and `ls *.txt` name `notes.txt`, and a word that a grep command looks for names each word that holds it when grep reads names: when it is given no file and the command before it in a pipe is `ls` or `find`, which print the names of files, as in `ls | grep notes` and `find . -type f | grep notes`. A grep command is `grep`, `egrep`, `fgrep`, or `rg`, called by its name or by a path, and so are `ls` and `find`. Each value of `-e` or `--regexp` is a word that grep looks for, so `ls | grep -e notes -e todo` names `notes.txt`; without one, grep looks for its first word after the options, and any other word is a file. After another command, such as `cat notes.txt | grep error`, `git log | grep error`, or `ps aux | grep node`, grep reads what that command prints, such as a file's lines, so the word that it looks for names nothing. A grep that reads files, such as `grep -q error app.log` or `ls | grep notes app.log`, names them as any other command does. jugi does not know which options take a value, so in `ls | grep -A 1 notes` it reads `1` as the word that grep looks for and `notes` as a file, and the check names nothing. Any other failure of that turn leaves it open which failure the report is about. In both cases the block keeps the platform that the agent named and gets no rule. Its `fix` is a `jugi edit` command that adds `--allowedTools` with a rule for each denied call of that last turn to the job's extra arguments: the exact command for a shell command, as `Bash(<command>)`, and the tool's name for another tool. A shell command of more than one line gets no rule. When a rule holds a character that the cleaning above would change, the `fix` says in words to add `--allowedTools` and the rule, and gives this form of a rule. When the job's extra arguments already allow every denied call, the `fix` says so instead and names no setting.

Codex also writes one JSON event per line. jugi reads the first `thread.started` event for the session id, the text of the last completed `agent_message` item for the report, the last `turn.failed` event for an error, and the last `turn.completed` event for the [tokens](#tokens). These rules decide a Codex run, and the first one that applies wins:

1. A blocked report blocks the run, even when a failed turn follows it.
2. A failed turn whose message says that Codex's own login failed, such as `401 Unauthorized`, blocks the run with reason `authentication` on `Codex`. The detail is Codex's message, and `fix` is `Log in with codex login.`
3. Any other failed turn ends the run `failed` with Codex's message. When the failed turn has no message, the run's message says how Codex ended and ends with the last lines of `stderr.log`.
4. A run without a message ends `failed`, and its message ends with the last lines of `stderr.log`.
5. A completed report ends the run `succeeded`.
6. A last message that is not a report ends the run `succeeded` with that message when Codex exits with code 0, or with `codex ended without a final message.` when the message is empty, and `failed` otherwise.

jugi does not read `error` events, because Codex writes one for each retry and the turn may still succeed. Codex reports no cost. `jugi logs` shows a failed turn that rule 2 decides as blocked on `Codex login`, and shows no line for a failed turn after a blocked report.

A blocked report with reason `permission` on `Codex sandbox` means that Codex's sandbox denied a command. jugi puts into that block's `fix` the `jugi edit` commands, for the job's id, that allow what the job lacks: `--permission workspace-write`, which Codex needs to write in the job's working folder and before the other two count, `--add-extra-arg=-c --add-extra-arg=sandbox_workspace_write.network_access=true` for the network, and `--add-extra-arg=--add-dir --add-extra-arg=<folder>` to write in another folder. When the job sets its mode in `extraArgs` instead of `permission`, the first command changes it there: it replaces the job's extra arguments with `--extra-arg` options that hold the same list with that mode changed to `workspace-write`, because Codex refuses a second mode. jugi reads what the job has from its `permission` and from the options of `codex exec` in its `extraArgs`, in each spelling that Codex takes, such as `-s read-only`, `-sread-only`, and `--sandbox=read-only`: `-s` or `--sandbox`, `--approve-for-me` or `--not-so-yolo`, which runs in `workspace-write`, `--add-dir`, `--dangerously-bypass-approvals-and-sandbox` or `--yolo`, and `-c` or `--config` with `sandbox_mode`, or with `sandbox_workspace_write` as an inline table or its keys `network_access` and `writable_roots`. An option beats `-c`. jugi reads these options as Codex does: it reads none after a `--` that ends Codex's options, and takes no `--` as the value of the option before it. It reads `-c` settings as Codex does too: the key is the text before the first `=`, trimmed, and split at its dots; the value is TOML, or the text without the quotes at its ends when it is not TOML, where TOML as Codex reads it allows a comment after the value, line breaks and comments between the parts of an inline table and a comma after its last pair, and strings of more than one line in three quotes; and the settings apply in order, so the last one of a key wins, and an inline table replaces what earlier settings gave its keys. A value of more than 80 arrays and inline tables inside one another, or with a key of more than 80 parts, is not TOML to Codex, and neither is an inline table that a dotted key adds to, so jugi reads such a value as text and claims nothing from it. A folder in `writable_roots` counts as one given with `--add-dir`, and a relative folder of either is in the job's working folder. A job that commits in its working folder also needs `--add-extra-arg=--add-dir --add-extra-arg=<folder>/.git`, because Codex keeps that `.git` folder read-only. The text names it only when the working folder holds a `.git` folder: a folder outside a repository has none, and a worktree that git made beside its repository holds a `.git` file and commits to the repository's own `.git` folder. It names the folder with the job's working folder, or by its real path when the path of the working folder goes through a link below its top level, because Codex refuses a writable folder whose path does. A folder of the job counts as that `.git` folder when Codex's sandbox makes that folder writable with it: Codex works out `.`, `..`, and doubled slashes from the text of the path, and follows only a link at its top level, such as `/var` or `/tmp`. It names none of these that the job has, and says which it has instead. `jugi edit --add-extra-arg` adds at the end of the extra arguments, where an option after a `--` would be the prompt, so for a job whose extra arguments end Codex's options with `--`, the steps that add an option say in words that it goes before the `--`, and that `jugi edit --extra-arg` gives every argument again. jugi does not read Codex's own configuration file or its profiles, so the text can name a setting that the configuration file already gives, and following that step changes nothing. For a job that runs with `danger-full-access`, it says that the sandbox did not deny the command and names no setting. A block counts as one on the sandbox when its platform starts with `Codex sandbox` in any case, such as `codex sandbox (network)`, so that a name the agent added words to still counts and `PayPal sandbox` does not. A block with another reason or on another platform does not get the commands.

The file holds whatever the agent read and wrote, such as file contents and command output.

## runs/&lt;job-id&gt;/&lt;run-id&gt;/stderr.log

The agent's standard error. `jugi logs --stderr` prints it unchanged. When the agent ends without a result, or a Codex turn fails without a message, the outcome's message ends with the last lines of this file. A Claude Code run has a result once it writes a `result` event, and a Codex run has one once it writes an `agent_message` item or a `turn.failed` event.

## runs/&lt;job-id&gt;/&lt;run-id&gt;/output.log

The standard output and standard error of the command of a command job, in the order the command wrote them. Only a run of a command job has this file, and such a run has no `events.jsonl` and no `stderr.log`. `jugi logs` prints it, cleaned as an outcome is, and `jugi logs --raw` prints it unchanged. `jugi logs --stderr` refuses a run of a command job.

The command's exit gives the outcome. Exit code 0 is `succeeded`, whose `summary` is the last line of this file that is not blank, or `The command printed nothing.` Any other exit code is `failed` with that code, and a signal is `failed` with the `exitCode` `null`. The `message` of a failure is the last three lines of this file that are not blank, joined with ` / `, or a sentence that names the code or the signal when the command printed nothing. jugi reads those lines from the last 64 KiB of the file. The time limit and a signal to `jugi run` end the run as they end a run of an agent.

## runs/&lt;job-id&gt;/&lt;run-id&gt;/precheck.log

The standard output and standard error of the precheck, in the order it printed them. Only a run whose job has a precheck has this file. When the agent or the command did not start, `jugi logs` prints it, cleaned as an outcome is.

jugi creates `events.jsonl`, `stderr.log`, `output.log`, and `precheck.log` with mode `0600` before the process that writes them starts. They are not written under a temporary name, so a reader can see a partly written last line.

## runs/&lt;job-id&gt;/&lt;run-id&gt;/report-schema.json

Only a Codex run has this file. It holds the JSON Schema of the report that every run ends with, the same schema that Claude Code gets as an argument. jugi writes it just before `command.json`, and Codex reads it through `--output-schema`. Codex has no option that adds to its system prompt, so jugi puts the instruction that asks for the report in front of the job's prompt on Codex's standard input. For Codex, the instruction has one more paragraph, unless the job runs with `danger-full-access`. It tells the agent to go by what Codex itself says in every turn about its sandbox: the sandbox mode, whether network access is restricted or enabled, and which folders are writable. A command that failed because it needed something that Codex says is restricted is a sandbox denial, to report with reason `permission` on `Codex sandbox`, and any other failure is not. A host name that cannot be resolved is a sandbox denial only while network access is restricted.

## Logs that retention deleted

Once a day, retention deletes the logs of each run that is older than both the job's `logDays` days and its `catchUpMinutes` minutes: every file and folder in the run folder except `run.json`, as [Scheduler](scheduler.md#retention) describes. The run folder and its `run.json` stay for `historyDays`, so `jugi runs`, `jugi stats`, and the status still read the run. The run that is going keeps its logs. While no run is going, the run that the job needs attention for keeps them too, until a pause, a resume, or a newer run clears the block.

Before retention deletes `command.json`, `events.jsonl`, `stderr.log`, `output.log`, or `precheck.log`, it creates an empty file with the same name and `.deleted` added, such as `events.jsonl.deleted`. A reader can therefore tell a log that retention deleted from one that the run never wrote. Once nothing else is left, retention creates the empty file `logs.deleted`, and later passes do not look in the folder again. A pass that stops halfway leaves each log either in place or deleted with its mark there, and no `logs.deleted`, so the next pass deletes the rest. A log next to its mark is read as before.

The readers say what happened, without a number of days, because the job's `logDays` may have changed since:

- `jugi logs` prints the run's line from `run.json`, then says that jugi deleted the logs of the run when they passed the days that the job kept logs, and that `jugi runs` and `jugi stats` still read its record. When the agent or the command did not start, it says so, and when the run had a precheck, it says that jugi deleted what the precheck printed.
- `jugi logs --raw` and `jugi logs --stderr` exit `1` and say that jugi deleted the file and how to see the run's outcome.
- The menu bar app explains a precheck's block from `precheck.log`, which retention keeps while the job needs attention. When the file is gone anyway, as after the clock was set back, the app shows the detail that `run.json` keeps and says that jugi deleted the rest of what the precheck printed.
- `jugi stats` counts a run with `command.json.deleted` as a run whose agent or command started.

## Disk that runs take

`jugi stats` shows the disk that each job's run folders take, as `du` counts it. On APFS, a file that is not empty takes whole blocks of 4 KiB, and a folder or an empty file takes none. As `du` does, it counts what it can read. For each file or folder that it cannot read, such as a folder whose permissions keep the user out, it prints an error that names the path, still shows the job, and exits with 1.

A run that answered one word took this much, with Claude Code 2.1.341 and Codex 0.174.0:

| Agent | Run folder | What fills it |
| --- | --- | --- |
| Claude Code | 48 KiB | `events.jsonl` takes 40 KiB. More than half of it is the `init` event, which lists every tool, plugin, and skill that Claude Code has, so it grows with what is installed. |
| Codex | 20 KiB | Five files of less than 1 KiB, which take 4 KiB each. |

A run of a command job that printed three lines took 12 KiB: `run.json`, `command.json`, and `output.log`, each less than 1 KiB.

A run that reads files and runs commands takes more, because `events.jsonl` holds whatever the agent read and wrote. jugi puts no limit on the size of `events.jsonl`, `stderr.log`, `output.log`, or `precheck.log`. The agent, the command, and the precheck write them for as long as they run, and `timeoutMinutes` bounds only how long that is.

Retention bounds how long they stay. Once a day, `jugi tick` deletes the logs of the runs older than the job's `logDays` and the run folders older than its `historyDays`, but neither of a run younger than its `catchUpMinutes`, as [Scheduler](scheduler.md#retention) describes. Just before a pass, a job therefore holds up to one more day of runs, and of logs. A run folder whose logs are gone takes 4 KiB, its `run.json`, because the marks that it holds are empty. At the defaults of 7 days of logs and 30 days of history, with run folders of the sizes above:

| Job | Runs kept | Runs that keep their logs | Claude Code | Codex |
| --- | --- | --- | --- | --- |
| Hourly | 720 to 744 | 168 to 192 | 10.0 to 11.2 MiB | 5.4 to 5.9 MiB |
| Every minute | 43,200 to 44,640 | 10,080 to 11,520 | 602 to 669 MiB | 326 to 354 MiB |

A job whose `logDays` is at least its `historyDays` keeps the logs of every run that it keeps. At 30 days, the hourly job then takes 33.8 to 34.9 MiB with Claude Code and 14.1 to 14.5 MiB with Codex, and the job that runs every minute takes 1.98 to 2.04 GiB and 844 to 872 MiB.

### Records that the agents keep

Each run also leaves the agent's own record of its session outside the jugi home, and jugi never deletes it.

- Claude Code writes `~/.claude/projects/<folder>/<session-id>.jsonl`, where `<folder>` is named after the job's working folder, and the folder `~/.claude/file-history/<session-id>/`. A session that starts subagents, or that keeps a long tool output in a file, also writes the folder `~/.claude/projects/<folder>/<session-id>/`. `CLAUDE_CONFIG_DIR` moves `~/.claude`. Claude Code deletes session transcripts and other application data once they are older than the `cleanupPeriodDays` setting, 30 days by default, in a sweep that it runs after a session starts, as the [Claude Code settings documentation](https://code.claude.com/docs/en/settings) says.
- Codex writes `~/.codex/sessions/<year>/<month>/<day>/rollout-<time>-<session-id>.jsonl`. `CODEX_HOME` moves `~/.codex`. Codex keeps these records until a person deletes them. The source of Codex 0.174.0 has no code that deletes a session by its age.

These records take more disk than the run folders. The one-word runs above left 388 KiB of records with Claude Code, 384 KiB of it in the `.jsonl` file, and 220 KiB with Codex. At those sizes, a job that runs every minute keeps about 16 GiB of Claude Code records, and adds about 9 GiB of Codex records every 30 days.

A job can ask the agent not to save its sessions, with `--no-session-persistence` for Claude Code or `--ephemeral` for Codex in its `extraArgs`. Then `jugi open` cannot continue the conversation of its runs.

## Running the agent

### Run environment

A run never inherits the environment of the command that started it, so a job behaves the same whether a person starts it from a terminal, an agent starts it from inside its own session, or launchd starts it.

1. jugi starts the user's shell from the user database as a login and interactive shell, `<shell> -l -i`, in the home folder and with standard input at `/dev/null`. The shell gets only these variables: `HOME`, `USER`, `LOGNAME`, and `SHELL` from the user database, `TMPDIR` set to the user's temporary folder, `PATH=/usr/bin:/bin:/usr/sbin:/sbin`, and `SSH_AUTH_SOCK` when the caller has it.
2. The shell prints its environment between two random markers. jugi reads only what is between them, so startup files may print anything.
3. When that shell fails or does not finish in 20 seconds, jugi tries `<shell> -l`. When that fails too, the run ends `failed` with a message that says what to check. When `<shell> -l` gives the environment and the agent is not on its `PATH`, the message also says how `<shell> -l -i` failed, because startup files that only an interactive shell reads often add the agent's folder to `PATH`.
4. jugi drops `PWD`, `OLDPWD`, `SHLVL`, and `_`, sets `LANG=en_US.UTF-8` when none of `LC_ALL`, `LC_CTYPE`, and `LANG` is set, and lays the job's `env` on top.
5. jugi finds the agent's executable by looking in each folder of that `PATH`. It never asks the shell, because in an interactive shell the agent's name can be an alias. A command job starts `/bin/sh`, so jugi looks for no executable.

The shell, the login check, the precheck, and the agent each start in a session of its own. None of them has a controlling terminal, even when a person types `jugi run` in a terminal, so a run from a terminal behaves like a run that launchd starts. An interactive shell that shared jugi's terminal would try to take the terminal over and be stopped until the shell's 20 seconds ran out. To stop one of these processes, jugi signals the process group that its session starts with, whose id is the process's pid.

jugi keeps at most the first 4 MiB of what the login shell and the login check print. Then it closes the pipe that it reads them through, so their next write fails. The environment takes at most 1 MiB of that. The shell hands its environment to `/usr/bin/env`, which prints it, and macOS limits a program's arguments and environment together to 1 MiB (`ARG_MAX`). A login check that is cut short gives no answer. A login shell that is cut short before the end of its environment fails. jugi tells this from how the shell ended: the closed pipe stops the shell's next write, or its last command's, with SIGPIPE, so the shell is stopped by that signal or, as `sh` does, exits with code 141. The run's message then says that the shell printed more than jugi reads. A shell that ignores SIGPIPE, for example because a startup file runs `trap '' PIPE`, is not stopped. Its writes fail instead, its last command still exits with code 0, and the message says only that it exited with code 0 without printing its environment.

jugi never writes to disk a value that it read from the login shell, and it never prints one. It writes the values of the job's `env` to [`job.json`](#jobsjob-idjobjson), with the mode `0600` that keeps other users from reading that file. `jugi show --json` prints those values.

### Steps before the agent starts

- When the job's `cwd` does not exist, the run ends `failed` with a message that names the folder.
- The login check runs the agent's own status command in the job's `cwd` with the run environment, for at most 30 seconds. It makes no model call. jugi reads one stream of the command and discards the other. For Claude Code, it reads `loggedIn` from what `claude auth status --json` prints on standard output. For Codex, it reads the line `Not logged in`, or a line that starts with `Logged in`, from what `codex login status` prints on standard error. jugi keeps nothing else of that output, because the output names the account. A check that gives no answer, such as an unknown command or a check that runs out of time, does not block the run. A command job has no login check.
- The precheck runs as `/bin/sh -c <precheck>` in the job's `cwd` with the run environment, for at most 2 minutes. Its output goes to `precheck.log`.

### The agent

The agent starts in a session of its own, in the job's `cwd`, with the run environment. The prompt goes to its standard input. Its standard output goes to `events.jsonl` and its standard error to `stderr.log`.

The command of a command job starts the same way, as `/bin/sh -c <command>`, with standard input at `/dev/null`. `/bin/sh` reads no startup file, so the aliases and functions of the user's shell are not there, while its exported variables are. The command's standard output and standard error both go to [`output.log`](#runsjob-idrun-idoutputlog). The time limit, the signals, and the process group below hold for it as for an agent.

When the run lasts longer than `timeoutMinutes`, jugi sends SIGTERM to the agent's process group, waits 5 seconds, and sends SIGKILL to whatever is left. The run ends `timedOut`. When `jugi run` gets SIGINT, SIGTERM, or SIGHUP, it stops the group the same way, and the run ends `failed` with the message `interrupted`. `jugi stop` and **Stop run** in the menu bar app send it SIGTERM, as [Stopping a run](#stopping-a-run) describes. In both cases, the run ends `blocked` instead when the agent's last result already reported a block, as [Outcome](#outcome) describes. Ctrl-C in a terminal sends SIGINT to `jugi run` alone, because the agent is in another session. A login check or a precheck that runs out of time is stopped the same way. Each limit holds whether the process closes its output, never writes, or writes without end.

When the login shell, the login check, the precheck, or the agent ends, jugi sends SIGKILL to whatever is left in that process's group, such as a command started in the background.

A process that leaves the agent's process group is out of jugi's reach at the time limit and at the end of the run. A process leaves it by starting a session of its own, as the commands of Claude Code's Bash tool do, or by starting only a process group of its own. When `jugi run` itself is killed with SIGKILL, the agent keeps running and the job lock is free, so another run of the job can start.

### Exit codes of jugi run

| Code | Meaning |
| --- | --- |
| `0` | The run succeeded. |
| `1` | The run failed or timed out. |
| `2` | The run was blocked. |
| `3` | Nothing ran: the run was skipped, another attempt had already claimed its fire time, the job was paused or removed, a scheduled run's fire time was not after the moment the job was armed, or no job has that id. |

When jugi itself cannot go on, for example because it cannot create a file in the run folder, it prints an error that names the file and exits `1`.

`jugi run --dry-run` reads the run environment, finds the agent, and checks its login, then prints the command it would start. It writes nothing. It exits `0` when the agent would start, with the code the run would end with when it would end before the agent starts, and `3` when nothing would run. When the run would end on a block, the error is the block's detail followed by its `fix`, as `jugi run` prints them. The dry run stops before the precheck, so the only block it can end on is the agent's login. For a command job, the dry run reads the run environment and checks the working folder, then prints the `/bin/sh -c` command.

## scheduler/

Files of the scheduler, which [Scheduler](scheduler.md) describes.

| File | Contents |
| --- | --- |
| `.lock` | An empty file. `jugi scheduler on` and `jugi scheduler off` hold an advisory lock on it while they change the launchd entry of the home, so that two of them take turns. The kernel gives the lock back when the command ends, however it ends. jugi never follows a symbolic link here. When `on` cannot lock this file, it says why and what to delete or change in the home. For a full disk or a disk mounted read-only, it gives the system's words and says to fix that problem. |
| `heartbeat` | The time of the latest tick on the first line, in the same time format as the JSON files, and on a second line the id of the launchd entry that started the tick. A tick that a person runs writes only the first line. The health check reads the time to tell whether ticks are running, and `jugi scheduler on` reads the id to tell whether the entry it just loaded has ticked. |
| `retention` | The time of the latest retention pass, in the same form as the first line of `heartbeat`. A tick deletes what retention lists when this time is a day old or more, or later than now, as after the clock was set back. |
| `tick.log` | What `jugi tick` and the runs it starts write to standard error. launchd opens this file, not jugi, and creates it with mode `0644`. The mode `0700` of `scheduler/` keeps other users from reading it. |
| `tick.log.old` | A copy of the previous `tick.log`, with mode `0600`. When `tick.log` is larger than 512 KiB, a tick copies it here and empties it in place, so the two stay under about 1 MiB. |

## Status

A job's status is computed from these files each time it is read. It is never stored. The first rule that matches decides it.

1. **running**: the newest run that is not `skipped` has no outcome, and its job lock is held.
2. **needsAttention**: the newest counted run ended `blocked`, whether or not the job is paused. A counted run is one that is not `skipped` and ended after `armedAt`. A run with no outcome whose lock is free was interrupted, and it counts as `failed` with `exitCode` `null`, ending when it started.
3. **paused**: `enabled` is `false`.
4. **idle**: otherwise. An idle job has a next fire time.

A job's last run is its newest counted run, or when no run counts, its newest run that is not `skipped`. A job that needs attention needs it for its last run. `jugi list`, `jugi show`, and the menu bar app show the last run of a paused or idle job also when it ended before `armedAt` and does not count.

## Schedule

`schedule` is a cron expression of five fields separated by spaces, read in the Mac's local time zone.

| Field | Values |
| --- | --- |
| minute | 0 to 59 |
| hour | 0 to 23 |
| day of month | 1 to 31 |
| month | 1 to 12 |
| day of week | 0 to 7. Both 0 and 7 are Sunday. |

Each field is a list of items separated by commas. An item is `*` for every value, a value such as `5`, a range such as `1-5`, or one of these followed by a step: `*/15`, `1-5/2`, or `10/20`, which counts from 10 to the end of the field. Names such as `MON` and shortcuts such as `@daily` are not accepted.

When both day fields are restricted, which means neither starts with `*`, a day matches when either field matches. Otherwise a day must match both fields.

A local time that a daylight-saving change skips does not fire that day. A local time that occurs twice fires once, the first time it occurs.

`jugi add` and `jugi edit` also accept these shortcuts and store the cron expression they stand for:

| Option | Stored `schedule` |
| --- | --- |
| `--daily 07:05` | `5 7 * * *` |
| `--weekdays 07:05` | `5 7 * * 1-5` |
| `--hourly` | `0 * * * *` |
