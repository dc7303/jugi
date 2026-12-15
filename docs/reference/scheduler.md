# Scheduler

launchd, the program manager built into macOS, starts `jugi tick` once a minute from one entry. This page describes what a tick does, which fire time is due, which records expire, what the launchd entry holds, the commands that turn the entry on and off, and how `jugi doctor` checks that due jobs start. [Files](files.md) describes the job and run files these rules read.

## The tick

`jugi tick` does these steps in order, then exits:

1. When `scheduler/tick.log` is larger than 512 KiB, it copies the file to `scheduler/tick.log.old`, which replaces an older `tick.log.old`, and empties `tick.log`.
2. It writes the [heartbeat](#the-heartbeat).
3. It decides each job by the rules in [When a fire time is due](#when-a-fire-time-is-due). For each job whose latest fire time T is due, it starts `jugi run <job-id> --scheduled-for <T>` and does not wait for it.
4. Once a day, it deletes what [retention](#retention) lists.

The tick never waits for a run, never reads a run's event stream, and never uses the network. It starts the due runs before it deletes anything, so a slow deletion never delays a run.

Each run starts from the same executable as the tick, in a session of its own. Its standard input and standard output are `/dev/null`, and its standard error is the tick's, so its errors go to `tick.log` too. jugi writes each line of standard error in one piece, so the errors of runs that fail at the same moment, such as those of every job behind a link at `runs/`, do not mix there. It gets the tick's environment with `JUGI_HOME` set to the tick's home, and like every run it reads its own environment from the login shell.

launchd opens `tick.log` each time it starts the tick, and it creates the file when the file is missing. A run that is still going keeps writing to the `tick.log` that launchd opened for the tick that started it. The tick therefore empties `tick.log` in place instead of moving it: after two moves, such a run's late errors would go to a file that no longer has a name. launchd opens the file to append, so the lines after the emptying start the file again. A line that a run writes between the copy and the emptying is lost. `tick.log` and `tick.log.old` together stay under about 1 MiB.

The file `scheduler/retention` holds the time of the latest retention pass, in the same format as the heartbeat. A pass is due when the file is missing, holds a time 24 hours or more before now, or holds a time after now. The tick writes the time before it deletes anything. A pass that stops halfway is therefore finished by the next day's pass, and it does not start again every minute.

A job that cannot be read, or a run that cannot be started, does not stop the others. The tick writes one line for each problem to standard error, such as `2026-12-08T10:00:00Z jugi tick: daily-report: Cannot start /opt/example/bin/jugi: ...`. The line starts with the time of the tick. A line that cannot be written, such as when the disk is full, is dropped, and the tick goes on. The tick exits with `1` when it could not do its own work: write the heartbeat, list the jobs, or start a due run. It exits with `2` instead when it could not write the heartbeat because the disk is full. `tick.log` lies on that disk and then holds nothing, and APFS, the file system of every Mac's startup disk, still shows a few free megabytes when it refuses every write, so only the exit code can say that the disk is full. A problem that belongs to one job, such as a `job.json` that cannot be read, and a problem of retention are written to `tick.log` too, but they leave the exit code `0`, and `jugi doctor` shows a job's problem on that job's line. launchd keeps the exit code, so `jugi scheduler status` and `jugi doctor` call the scheduler broken only when the tick could not do its own work. The health that the menu bar app reads finds the two folders without which a tick fails, a `scheduler/` that the user cannot write to and a `jobs/` that cannot be listed, as soon as they change, so it agrees with them there. What only a check that asks launchd finds is listed under [Health](#health).

A job whose run folders cannot be created, such as one whose `runs/<job-id>/` is not writable or is a symbolic link, behind which a run creates nothing, is still started when it is due. Its run fails before it claims the fire time and writes why to `tick.log`, so each tick starts it again until the fire time is more than `catchUpMinutes` minutes old. The tick does not check the folder itself. The runner is the one place that creates run folders, a check in the tick could disagree with it, and a run that fails at its first step costs one short process a minute. The job therefore starts by itself in the minute after the folder is fixed. The fix for a link at `runs/` or `runs/<job-id>/` is the exception: it pauses the job until the link is gone, and resuming arms it again, so that fire time never runs, as [Files](files.md#keeping-runs-on-another-disk) says. `jugi doctor` fails such a job and names the folder and the fix.

Each step can run twice. A second tick for the same minute may start a second `jugi run` for T before the first run has created T's run folder. That second run finds the folder and ends without starting the agent. A heartbeat or retention time that is written twice holds the later time.

`jugi tick --dry-run` prints each job's decision. It writes no heartbeat, starts nothing, and deletes nothing. It exits with the code that a tick would exit with as far as reading can tell: `1` when the jobs cannot be listed, and `0` otherwise. A job that cannot be read is printed with its problem, and it leaves the exit code `0`, because it does not change the exit code of a tick either.

`jugi tick --json` prints the report of the tick. `--dry-run --json` prints the decisions in the same form.

| Key | Value |
| --- | --- |
| `time` | The time of the tick. |
| `passed` | `false` when the tick could not write the heartbeat, list the jobs, or start a due run, and `true` otherwise. A dry run gives `false` only when the jobs cannot be listed. |
| `jobs` | One object for each job, in id order: `id`, `decision`, `pid`, and `problem`. `decision` has a `kind` that is one of the decisions in the next section. It also has a `fireTime`, except for `paused` and `noFireTime`. A `superseded` decision also has `byRunId`. `decision` is `null` when the job cannot be read. `pid` is the process id of the run that the tick started, or `null`. |
| `problems` | Each problem, in the order the tick met it. |

## When a fire time is due

For each job, the tick looks only at the latest fire time at or before now. Call it T. Earlier fire times are never started, even when they were missed.

The reasons not to start T are checked in this order, and the first one that applies decides. When none applies, T is due.

| Decision | When |
| --- | --- |
| `paused` | `enabled` is `false`. |
| `noFireTime` | The schedule has no fire time in the eight years up to now. |
| `claimed` | T's run folder already exists, such as `runs/<job-id>/20261208T100000Z-s/` when T is 10:00 UTC on 2026-12-08. T ran, is running, was skipped, or was claimed by a start that died before it wrote `run.json`. A start that stops on an error before then deletes the folder. |
| `beforeArmedAt` | T is at or before `armedAt`. |
| `tooLate` | T is more than `catchUpMinutes` minutes before now. |
| `needsAttention` | The job's status is `needsAttention`. |
| `superseded` | The newest counted run ended at or after T, or the run that is going started at or after T. |
| `due` | None of the above. |

The first five checks read no run record. Only `needsAttention` and `superseded` read `run.json` files, the same ones the job's status reads.

A run that started before T and is still going does not stop T. T is due, and the run that the tick starts for T finds the job lock held and ends as `skipped` with reason `overlap`.

That run can end between the tick's decision and the moment the run started for T takes the lock. The run for T then finds the lock free and reads the earlier run's record again. When the earlier run ended at or after T, it was going at T, and T ends as `skipped` with reason `overlap` as well. It does the same when the earlier run ended `blocked` in a way that counts, because the job needs attention. Either way the job's status still shows the earlier run, so a run that ended blocked keeps the job waiting for a person. The run for T also checks the job again, and leaves nothing behind when a person paused it, resumed it, or changed its schedule after the tick. Step 5 of a run in [Files](files.md#run-ids-and-run-folders) lists these checks in order.

## Catching up

A Mac that sleeps or is off misses fire times. At the first tick after it wakes, T is the latest missed fire time, and every earlier one is dropped. T runs when it is at most `catchUpMinutes` minutes late. A fire time exactly `catchUpMinutes` minutes old still runs, and one a second older does not.

A counted run that ended at or after T, such as a run a person started after waking the Mac, stands in for T, so T does not run as well.

## Retention

Retention lists what to delete: the expired runs of each job, the runs whose logs expired, and the leftovers in the home. Listing deletes nothing. The tick deletes what it lists at most once a day.

A run folder expires when the time in its run id is more than `historyDays` days before now and also more than `catchUpMinutes` minutes before now. The second condition keeps the claim of a fire time that could still be caught up. While the job's settings stay the same, deleting a claim therefore never makes its fire time due again. When `catchUpMinutes` is raised later, a fire time whose claim was already deleted can be due again, if no kept counted run ended at or after it. Expired runs are listed oldest first.

These runs never expire, whatever their age:

- the run that is going,
- the job's last run, as [Status](files.md#status) defines it,
- while a run is going, the last run before it.

Deleting any of them could change the job's status, for example by clearing `needsAttention`.

The logs of a run expire when the time in its run id is more than `logDays` days before now and also more than `catchUpMinutes` minutes before now. The second condition keeps the logs of a run whose fire time could still be caught up, because the tick that starts that run may run the day's pass while the run writes its first `run.json`. For each run whose logs expired, oldest first, the tick deletes everything in the run folder except `run.json`, leaves an empty mark in place of each log that a reader looks for, and leaves `logs.deleted` once nothing else is left, as [Files](files.md#logs-that-retention-deleted) describes. A folder with `logs.deleted` is not listed again. The run folder itself stays until it expires as above, because it is also the claim of its fire time. A `logDays` above `historyDays` therefore keeps the logs as long as the run folder.

These runs keep their logs, whatever their age:

- the run that is going,
- the run that the job needs attention for, also while the job is paused.

The menu bar app explains a precheck's block from `precheck.log`, and `jugi logs` shows what the agent did before it was blocked. Once a pause, a resume, or a newer run clears the block, the logs of that run expire like the others. While a run is going, the last run before it keeps its run folder but not its logs.

A leftover is a file or folder that an interrupted write left under a temporary name. Each atomic write and each `jugi add` uses such a name until it renames its file or folder into place. The name is a dot, the name the write was for, a dot, a UUID in capital letters, and `.tmp`, such as `.job.json.0F3C2A51-6E0B-4C4E-9F2D-7A1B3C5D9E80.tmp`. A name that differs in any part, such as a UUID in small letters or a missing leading dot, is not a leftover.

A leftover expires when it was last modified more than a day before now. A leftover folder is listed whole. Retention looks for leftovers only where they would otherwise stay:

| Folder | Leftovers of |
| --- | --- |
| `jobs/` | A `jugi add` that stopped before it renamed the new job's folder into place. |
| `jobs/<job-id>/`, for each job | Writes of `job.json` and `prompt.md`. |
| `scheduler/` | Writes of the heartbeat and of the retention time. |

Retention looks inside a run folder only to delete its logs, and a leftover there goes with them.

Retention never deletes anything that it reaches through a symbolic link below the home. It opens each folder below the home without following a link, and it deletes each entry by name in its folder. When a folder on the way to what it deletes is a link, such as `runs/`, `runs/<job-id>/`, `jobs/`, or `jobs/<job-id>/`, the pass skips what lies behind that link, writes one line that names the link, and goes on with the rest. A link in place of an expired run folder or of a leftover is deleted itself, and so is a link inside an expired run folder or inside a run folder whose logs expired. A link in place of a run folder whose logs expired stays, because it holds the claim of its fire time, and the pass writes the line that names it. What such a link points to stays. The home itself may be a link, or lie behind one, because the person chose that path. A run creates nothing behind a link either, so no run of a job whose `runs/` or `runs/<job-id>/` is a link starts, and `jugi doctor` fails that job and names the link.

## The launchd entry

| Home | Label |
| --- | --- |
| `~/.jugi`, the default | `io.github.dc7303.jugi.tick` |
| Any other folder | `io.github.dc7303.jugi.tick.` followed by the first 8 hexadecimal digits of the SHA-256 of the home's path |

The path that is hashed is the home's path as it is written, made absolute against the current folder. `.`, `..`, repeated slashes, and a trailing slash are removed by their spelling alone, so `/srv/jugi-test/` and `/srv/./jugi-test` give the same label. jugi reads nothing from the file system to do this. The label is therefore the same before the home exists, while it exists, and after it is deleted. Links are kept too. On macOS, `/tmp/jugi-test` and `/private/tmp/jugi-test` name the same folder, but they are two homes with two labels and two entries, so always write a home the same way.

The path is hashed as UTF-8 in Unicode normalization form C. For example, the home `/srv/jugi-test` gets the label `io.github.dc7303.jugi.tick.c736b643`. Two homes therefore get two entries, and neither replaces the other.

The entry file is `~/Library/LaunchAgents/<label>.plist`, an XML property list with these keys:

| Key | Value |
| --- | --- |
| `Label` | The label. |
| `ProgramArguments` | The path of the `jugi` executable, then `tick`. |
| `StartCalendarInterval` | An empty dictionary, so launchd starts the tick every minute. |
| `AbandonProcessGroup` | `true`, so runs that the tick starts keep going after the tick exits. |
| `RunAtLoad` | `true`, so the tick also runs when the entry is loaded. |
| `ProcessType` | `Interactive`, so a run that the tick starts gets priority 31, the priority of a process started from a terminal, and takes about as long as the same run started by hand. See [The priority of scheduled runs](#the-priority-of-scheduled-runs). |
| `StandardErrorPath` | `<home>/scheduler/tick.log`. |
| `EnvironmentVariables` | `JUGI_ENTRY_ID`, a new UUID for each entry that `jugi scheduler on` writes, which each tick writes into the [heartbeat](#the-heartbeat). For a home other than the default, also `JUGI_HOME` set to the home's path, so the tick reads the same home. |

The entry for the home `/srv/jugi-test`, with the keys in the order jugi writes them:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>AbandonProcessGroup</key>
	<true/>
	<key>EnvironmentVariables</key>
	<dict>
		<key>JUGI_ENTRY_ID</key>
		<string>0F3C2A51-6E0B-4C4E-9F2D-7A1B3C5D9E80</string>
		<key>JUGI_HOME</key>
		<string>/srv/jugi-test</string>
	</dict>
	<key>Label</key>
	<string>io.github.dc7303.jugi.tick.c736b643</string>
	<key>ProcessType</key>
	<string>Interactive</string>
	<key>ProgramArguments</key>
	<array>
		<string>/path/to/jugi</string>
		<string>tick</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>StandardErrorPath</key>
	<string>/srv/jugi-test/scheduler/tick.log</string>
	<key>StartCalendarInterval</key>
	<dict/>
</dict>
</plist>
```

In the entry for the default home, `EnvironmentVariables` holds only `JUGI_ENTRY_ID`.

### The priority of scheduled runs

launchd gives the processes of an entry a priority by its `ProcessType`, and the runs that the tick starts keep it. `Background` gives 4 and confines the processes to the efficiency cores and throttles their disk work. `Standard` gives 20. `Interactive` gives 31, the priority of a process started from a terminal.

jugi first used `Standard`, which took as long as a run by hand on a Mac with cores to spare. With one CPU-bound loop for each core, a precheck of a scheduled run took 30.9 s and 74.5 s for work that took 3.5 s and 8.4 s in a run that `jugi run` started in the same second. Twice the precheck passed its limit of 120 seconds, so the run ended blocked and the job stopped starting. With no loops and a load average of 15.6, the scheduled run was 4.4 times slower. With `Interactive`, the scheduled run got priority 31 and took as long as the run by hand.

So the entry says `Interactive`. A run is work that the person asked for, a developer's Mac is often busy just when an agent runs, and a starved precheck ends as a block that waits for a person although nothing needs one. `man launchd.plist` says that `Interactive` jobs run with the same resource limits as apps, that is, none, and that the value should be used only when an app's ability to be responsive depends on it and the job cannot be made `Adaptive`. A scheduled run is not such a job, so jugi goes against that advice for the reasons above. To go back, change the value in `LaunchdEntry.swift` to `Standard` and run `jugi scheduler on` again. The live check `scripts/live/p5-scheduler.sh` then fails its check 8, which requires the priority of a process that the script starts, and its check 12, which runs a scheduled run and a run by hand while busy loops keep every core busy.

## Turning the scheduler on and off

The `jugi scheduler` commands act on the entry of the home that `JUGI_HOME` names, or of `~/.jugi`. They call `/bin/launchctl` in the user's GUI domain, `gui/<uid>`.

`jugi scheduler on` ends in the same state whether the entry is missing, loaded, or loaded with an older program path. First it creates the home and `<home>/scheduler/` with mode `0700` when they are missing. launchd opens `tick.log` in that folder for each tick, and it would otherwise create the missing folders itself. On macOS 26, launchd gives the home mode `0755` and `scheduler/` mode `0744`, which let other users list them. Then the command takes the lock described below, unloads any entry loaded under the label, writes the entry file, and loads the new file. Then it waits up to 10 seconds for the tick that launchd runs at load, and looks every 0.05 seconds. The new entry has a new id in `JUGI_ENTRY_ID`, and each tick writes the id that it got into the heartbeat, so the command counts only a heartbeat that holds the id of the entry it loaded. A tick of the entry before does not count, even one that ends after the unload, and neither does a `jugi tick` that a person runs, which has no id. When no tick writes the id of the new entry into the heartbeat within the 10 seconds, the command says so and exits with `1`, and the entry stays loaded. A `jugi` built before entries had ids writes no id, so `--program` that names one always ends this way, although its ticks run. jugi never passes on the advice of `launchctl` to run it again as root.

The program in the entry is the path that this `jugi` was started with, made absolute against the current folder, with links kept. An entry that names a link, such as one that a package manager moves to each new version, therefore keeps working after an upgrade. `.`, `..`, and repeated slashes are removed when the shorter path names the same file, so a `jugi` started as `../bin/jugi` does not depend on the folder it was started from. When a `..` follows a link, the shorter path may name another file, and then the path stays as it was given. `--program <path>` names another executable. `jugi scheduler on` refuses a program that is not an executable file at an absolute path, and then it changes nothing. Run `jugi scheduler on` again after you move `jugi`.

`jugi scheduler off` unloads the entry and then deletes its file. It never leaves launchd running an entry whose file is gone, which the file-only health check would report as `off`. When launchd refuses to unload the entry, the command fails and keeps the file. It succeeds when there is nothing to remove.

`jugi scheduler on` and `jugi scheduler off` of one home take turns, so that two of them started at the same moment, such as from two terminals, cannot leave the entry file naming one program while launchd runs another. Each holds an advisory lock on `<home>/scheduler/.lock` from before its first call of `launchctl` until it ends, and the kernel gives the lock back when the command ends, however it ends. A command that finds the lock held says so once on standard error, and looks again every 0.05 seconds for up to 40 seconds. It measures this wait and the wait for the tick on a clock that setting the time of day does not move, so a clock set back during a wait does not make it longer. One command holds the lock for at most about 32 seconds: two calls of `launchctl`, which jugi stops after 11 seconds each, and the 10-second wait for the tick. When the 40 seconds pass, the command says that another `jugi scheduler on` or `off` holds the lock, leaves the launchd entry as it was, and exits with `1`. When two commands overlap, the one that takes the lock second ends last, and the entry file, the entry that launchd runs, and `jugi scheduler status` agree with it.

When `jugi scheduler on` cannot lock `.lock`, it leaves the launchd entry as it was, exits with `1`, and says why with one fix. No fix changes anything outside the home but one. When `scheduler/` is a symbolic link to a folder that the user can write to, `on`, `off`, and the tick all use that folder by design, so a fix that deletes `.lock` deletes jugi's own `.lock` in the folder that the link leads to.

| What is wrong | The fix |
| --- | --- |
| `.lock` is a folder, a symbolic link, or anything else that is not a file, or a file whose mode keeps the user from opening it to read and write. `on` never follows a link at `.lock`. | Delete `.lock`. When the user cannot write to `scheduler/`, first make it writable, such as with `chmod u+rwx`. |
| `scheduler/` is a symbolic link that does not lead to a folder that the user can write to, or that leads to a folder on a file system without advisory locks. The message names where the link leads. | Delete the link, and `on` creates the folder. |
| `scheduler/` is not a folder. | Move it away. |
| `.lock` is missing, and the user cannot write to `scheduler/`. | Make `scheduler/` writable, such as with `chmod u+rwx`. |
| The file system that holds the home has no advisory locks. | Run `jugi scheduler off`, move the home to a disk that has them, such as the startup disk, and set `JUGI_HOME` to its new path. |
| Anything else, such as a full disk, a disk mounted read-only, or a flag such as `uchg` on `.lock` or `scheduler/`. | The message gives the system's words, such as `Operation not permitted` for such a flag, and the fix is to fix that problem. |

Then run `jugi scheduler on` again. A tick could not write the heartbeat in a `scheduler/` that is not a folder the user can write to. A `.lock` that is not a usable file would leave every later `on` and `off` without the lock, and deleting it once gives the lock back. The fix deletes a link instead of changing what it leads to, because that lies outside the home, and moving the home would keep a link onto a file system without advisory locks. A run takes the lock of its job in the same home, so on a file system without advisory locks every run that the scheduler started would fail after it claimed its fire time. `jugi scheduler off` works there, because it goes on without the lock, and it unloads an entry that an earlier `jugi` loaded for the old path. `on` creates the home and `scheduler/` before it takes the lock, so in a new home they stay after it refuses. `jugi scheduler off` creates `scheduler/` for the lock in a home that exists, and never creates the home. Like `on` and the tick, it follows a `scheduler/` that is a symbolic link to a folder, and creates `.lock` in the folder that the link leads to. Where it cannot take the lock, such as in a home that does not exist or that the user cannot write to, it goes on without it, because turning the scheduler off must work there. An `on` that creates the home at that same moment could then leave launchd running an entry whose file is gone, and `jugi scheduler status` and `jugi doctor` report that with its fix.

Each call to `launchctl` has 10 seconds to answer. With two busy loops per core, `launchctl print`, `bootout`, and `bootstrap` each took at most 86 ms, so a call that has not answered within 10 seconds is stuck. jugi then ends that `launchctl` and every process in its process group, and says that `launchctl` did not answer within 10 seconds. A process that `launchctl` started in a session or process group of its own keeps running. The fix it gives is to run the same command again in a minute, and to restart the Mac when `launchctl` still does not answer. Because `jugi scheduler on` unloads the old entry before it writes the new file, a call that did not answer leaves the file naming what launchd may run: the old program while the old entry may still be loaded, and the new program once the new entry may have been loaded. `jugi scheduler status` describes that state, and `jugi scheduler on` or `jugi scheduler off` repairs it.

`jugi scheduler status` prints the label, the entry file, the program, what launchd says about the label, and the heartbeat with how long ago it was written, or how far after now it lies when the clock was set back. Then it prints each problem with its fix. When jobs cannot run, because their files cannot be read or their run folders cannot be created, it adds one line that names those jobs and says that `jugi doctor` shows why. It exits with `0` when the scheduler check of `jugi doctor` passes, and with `1` otherwise, whatever the jobs are. `--json` prints the object that `jugi doctor --json` prints under `scheduler`.

## The heartbeat

`<home>/scheduler/heartbeat` holds the time of the latest tick on its first line, in ISO 8601 UTC with whole seconds, such as `2026-12-08T10:00:00Z`. A tick that launchd started from an entry adds a second line with the entry's id, the value of `JUGI_ENTRY_ID`. A tick that a person runs has no id and writes only the first line. Each line ends with a newline. The file is written like the other files, under a temporary name and then renamed, with mode `0600`.

## Health

The health check reads the entry file of the home, the program that the entry names, and the heartbeat. It also checks that the user can write to `scheduler/` and can list `jobs/`, the two folders without which a tick fails. It starts no process, so it is cheap enough to run every few seconds.

| Health | When |
| --- | --- |
| `off` | The home has no entry file. The heartbeat is not read. |
| `ok` | The entry names a program that exists, and the heartbeat is fresh. |
| `broken` | At least one fault from the table below. All faults found are listed. |

| Fault | When |
| --- | --- |
| `entryUnreadable(path, problem)` | The entry file exists but cannot be read as a jugi entry. `path` is the entry file, and `problem` says what is wrong with it. The program is not checked. |
| `programMissing(path)` | The program is not an executable regular file at an absolute path. `path` is the program's path. |
| `heartbeatStale(last)` | The heartbeat is missing or unreadable, or holds a time more than 150 seconds before or after now. `last` is that time, or none. |
| `heartbeatUnwritable(folder, problem)` | The user cannot write to `scheduler/`, so a tick cannot write the heartbeat and exits with `1`. `folder` is the path of `scheduler/`, and `problem` says why, such as `Permission denied`. A missing `scheduler/` is not this fault, because a tick creates it. |
| `jobsUnreadable(folder, problem)` | `jobs/` cannot be listed, so a tick starts no run and exits with `1`. `folder` is the path of `jobs/`, and `problem` says why. A missing `jobs/` is not this fault: it holds no jobs. |
| `notLoaded` | launchd has not loaded the entry. Only a check that asks launchd finds this fault. The file-only check never reports it. |

A tick runs every 60 seconds, so a heartbeat older than 150 seconds means at least two ticks in a row did not run. A time more than 150 seconds ahead means the clock moved back since the last tick.

The file-only check and a check that asks launchd can still disagree in six cases. Only the check that asks launchd sees an entry that launchd has not loaded; a tick that could not start a due run for a reason other than a missing program, such as the limit on the number of processes; a tick that could not write the heartbeat into a folder that the user can write to, such as on a full disk, while the heartbeat that an earlier tick wrote is still fresh, for up to 150 seconds; an entry whose program launchd cannot start although it is an executable file, such as a script whose interpreter is missing, which launchd reports with exit code `78` while the heartbeat of the entry before is still fresh, for up to 150 seconds; and a tick that a signal ended after it wrote the heartbeat. And after a person fixes a fault, `jugi scheduler status` and `jugi doctor` report the exit code of the last tick, which failed, until the next tick ends a minute later, while the file-only check is `ok` at once.

`jugi scheduler status` and `jugi doctor` also ask launchd, with `launchctl print gui/<uid>/<label>`. The exit code of `launchctl print` says whether the label is loaded, and its output says how the last tick that ended ended: with an exit code, or by a signal, such as when the tick crashed. Apple does not document that output, so jugi reads it on a best-effort basis. It reads the number at the start of the value of `last exit code`, so `last exit code = 1` gives `1` and `last exit code = 78: EX_CONFIG` gives `78`, and the number at the end of the value of `last terminating signal`, so `last terminating signal = Abort trap: 6` gives signal `6`. launchd prints only the last end. launchd reports `78` when it could not start the tick at all, such as when the program is missing. `jugi tick` itself exits only with `0`, `1`, or `2`, so a tick that a signal ended did not end by itself.

## Checking with jugi doctor

`jugi doctor` checks that due jobs start by themselves. It prints one line for each check: `ok`, `FAIL`, or `skip`, then the check, then what it found. A failed line also says what fixes it. The command exits with `1` when any check fails, and with `0` otherwise. A skipped check does not fail.

| Check | Passes when | A failure names |
| --- | --- | --- |
| `scheduler` | The health is `ok`, launchd has the label loaded, and the last tick that ended exited with `0`. A label with no ended tick since it was loaded also passes. | Each fault, an entry that launchd has loaded but whose file is gone, a `launchctl` that fails, or the last tick's exit code or the signal that ended it. The fix is `jugi scheduler on` for a missing, unloaded, or unreadable entry, a missing program, or a tick that launchd could not start. For a heartbeat that is too old or a failed tick, the fix is to read `tick.log`, or, when the last tick exited with `2` because the disk is full, to free space on the disk that holds the heartbeat's folder, as a tick can then write nothing there. The fix names that folder with its symbolic links followed, so for a `scheduler/` that is a link onto another disk than the home's, it names the folder on that disk. For a tick that a crash ended, the fix is to read the newest `jugi` report in `~/Library/Logs/DiagnosticReports`. This holds except when launchd could not start the tick (exit code 78): launchd then writes nothing to `tick.log`, so the only fix is `jugi scheduler on` with the jugi in use. For a heartbeat ahead of the clock, the fix is to wait for the next tick. For a `scheduler/` that the user cannot write to, or a `jobs/` that cannot be listed, the fix is to make that folder writable or readable, such as with `chmod u+rwx`, or to move away a file that stands in place of `jobs/`. On a disk mounted read-only, where `chmod` cannot help, the problem gives the system's words, `Read-only file system`, and the fix is to fix that problem, as `jugi scheduler on` says. |
| `environment` | A run can read the environment of the login shell. The line names how the shell was started, such as `/bin/zsh -l -i`. | The runner's message about the login shell, with its fix. |
| One line for each agent | For the enabled jobs that share an agent and an `env`, a dry run of the first job would start the agent. The agent's executable is on the login shell's `PATH`, the working folder exists, and the agent's login check does not say that it is logged out. Command jobs that share an `env` get a line named `command`, which passes when the working folder exists, as a command has no login to check. | The outcome that a run would end with before the agent starts, such as blocked on Claude Code (authentication), then the block's fix when it has one, and `jugi doctor` to check again. |
| `jobs`, or one line for each job | No job needs attention, every job can be read, and a run folder can be created for each job. | When `jobs/` cannot be listed, one `jobs` line with the problem and the fix that the `scheduler` line gives for it. For a job that needs attention, the blocked run, the reason, the detail, and the block's fix, or "Fix that" when it has none, then `jugi run <job-id>` to run it again, as `jugi show` says it. For a job that cannot be read, the file, the problem, and one fix: the one in the problem, such as fixing the file by hand or updating jugi, or else to fix or remove that file. For a job whose run folders cannot be created, the folder or the link and the fix: `chmod u+rwx` for a folder that cannot be written, moving away a file that stands in place of the folder, deleting a symbolic link at the job's lock file with `rm`, or, for a symbolic link at `runs/` or `runs/<job-id>/`, behind which a run creates nothing, pausing the enabled jobs whose runs it holds with `jugi pause`, deleting the link with `rm`, putting the folder that it leads to in its place with `mv` to keep the runs, and resuming those jobs with `jugi resume`. When the link leads to no folder, the line says so and gives no `mv`. On a disk mounted read-only, the line gives the system's words instead of `chmod u+rwx`, and the fix is to fix that problem. jugi checks the job's runs folder, and when that is missing or cannot be looked at, the nearest folder above it that can, because a run creates the missing ones. |

The `environment` and agent checks run the same steps as `jugi run --dry-run`, with each job's own settings. A dry run starts the login shell and the agent's login check, so each agent line takes a second or two. Paused jobs get no dry run. A dry run that would start the agent shows how the shell was started. A dry run that ends after the shell was read, such as one blocked on the login, still shows that the shell works. When no job is enabled, or no dry run got as far as the shell, both checks are skipped.

`jugi doctor --json` prints an object with these keys:

| Key | Value |
| --- | --- |
| `passed` | `true` when every check passed or was skipped. |
| `scheduler` | `passed`, `label`, `file`, `health`, `faults`, `launchd`, `program`, and `heartbeat`. `health` is `off`, `ok`, or `broken`. Each fault has a `kind` named as in [Health](#health), with its values. `launchd` has a `kind` of `loaded` with `lastExitCode` and `lastSignal`, of which at most one is not `null`, `notLoaded`, or `unknown` with `problem`. |
| `environment` | `passed`, `kind`, `modes`, and `problem`. `kind` is `read`, `failed`, or `notChecked`. |
| `agents` | One object for each agent line: `passed`, `agent`, `jobs`, and `finding`. `finding` has a `kind` of `wouldStart` with the `command` that `command.json` would hold, `wouldEnd` with the `outcome`, or `dryRunFailed` with the `problem` that stopped the dry run. |
| `jobs` | One object for each job that needs attention, cannot be read, or cannot create its run folders. `needsAttention` has `id`, `runId`, `endedAt`, `reason`, `on`, `detail`, and `fix`, which is `null` when the block has no fix. `unreadable` has `id` and `problem`. `id` is `null` when the jobs cannot be listed. `cannotCreateRuns` has `id`, `folder`, which is the folder or the link that keeps the runs from starting, and `problem`. |
