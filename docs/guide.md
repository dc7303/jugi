# jugi user guide

jugi runs Claude Code, Codex, and shell commands on a schedule on your Mac and shows the state of each job in the menu bar. This guide shows how to install jugi, add a job, and read the menu bar. It also shows how to fix a blocked run, find what a run did, change the settings, and remove jugi. It assumes no programming knowledge and explains each term where the term first appears.

jugi is pre-release. This guide describes version `0.1.0-beta.2`, which you build from its source. For details that the guide leaves out, see the reference pages: [Files](reference/files.md), [Scheduler](reference/scheduler.md), and [Menu bar app](reference/menubar.md).

## What jugi does

jugi starts an agent at the times that you choose, and nobody has to sit at the Mac for it. It can also start a shell command, such as a script. This guide uses four words for that work:

- An *agent* is a program that works on your files by following written instructions. jugi runs two agents, Claude Code and Codex.
- A *prompt* is the written instructions that you give an agent.
- A *job* is work that jugi repeats. A job has a prompt, a schedule, an agent, and a folder that the agent works in. A *command job* has a shell command in place of the agent and the prompt.
- A *run* is one time that jugi starts the agent or the command of a job.

jugi has two parts:

- The *menu bar app*, `Jugi.app`, puts an icon in the menu bar, the strip at the top of the screen. It shows every job, and it lets you add, run, pause, edit, and delete jobs.
- The `jugi` *command* does the same in Terminal, the macOS app in which you type commands. It also prints what each run did.

Both parts read the same files, so a job that you add in one part shows in the other. Use the part that you prefer.

A run can stop because it needs you, for example when a login expired. jugi calls such a run *blocked*. jugi then holds the job, marks it in the menu bar, and posts a notification. After you fix the cause and a new run succeeds, the job runs on its schedule again.

A run can also fail or time out. jugi then marks the job too, with a red mark on its row in the panel, and posts a notification, but it does not hold the job, so the job runs again at its next scheduled time.

jugi starts the agent or the command under your account while nobody watches, and it keeps what they printed. Before a job handles a key, a token, or another secret, read [What jugi runs and what it keeps](#what-jugi-runs-and-what-it-keeps).

## Before you install

You need three things:

- A Mac with macOS 14 or later.
- Claude Code or Codex, installed and logged in, for jobs that run an agent. jugi starts the agent with the command that you type in Terminal, `claude` or `codex`. To log in, run `claude auth login` or `codex login`.
- Apple's developer tools, because jugi has no build to download and you build it yourself. Xcode 16 or later has them, and so do the Command Line Tools for Xcode 16 or later.

Terminal is in the Utilities folder of your Applications folder. If you have no developer tools, run this command in Terminal. macOS then opens a window that offers to install the Command Line Tools.

```sh
xcode-select --install
```

## Install jugi

jugi has no build to download, so a script builds it from its source and installs it.

1. Open Terminal.
2. Download the source of jugi, and go into its folder.

   ```sh
   git clone https://github.com/dc7303/jugi.git
   cd jugi
   ```

3. Run the install script. The build takes a few minutes.

   ```sh
   scripts/install.sh
   ```

   The script puts `Jugi.app` in your Applications folder and opens it. The jugi icon appears in the menu bar. jugi has no Dock icon. The script prints what it does:

   ```text
   Building jugi. This takes a few minutes.
   Added /Applications/Jugi.app/Contents/MacOS to PATH in /Users/you/.zshrc. Open a new Terminal window to use the jugi command.
   Installed jugi 0.1.0-beta.2 in /Applications/Jugi.app.
   Automatic runs are off. To turn them on, click the jugi icon in the menu bar and click Turn on, or run jugi scheduler on.
   ```

   The `Added` line is about the `jugi` command, which is inside `Jugi.app`. So that Terminal finds the command, the script added its folder to `PATH`, the list of folders where Terminal looks for commands. It wrote this line at the end of `~/.zshrc`, the file that zsh reads each time a Terminal window opens:

   ```sh
   export PATH="$PATH:/Applications/Jugi.app/Contents/MacOS"
   ```

   zsh is the program that reads your commands in Terminal, unless you chose another one. If you chose another one, the script prints this line and does not write it. Add the line to the startup file of that program.

   If your developer tools are missing or older than the ones that [Before you install](#before-you-install) names, the script says so and stops.

4. Open a new Terminal window, and check that the command works.

   ```sh
   jugi --version
   ```

   ```text
   0.1.0-beta.2
   ```

### Update jugi

To get a newer jugi, download the newest source, and run the install script again. In Terminal, go into the `jugi` folder that you downloaded, and run these commands:

```sh
git pull
scripts/install.sh
```

The script builds the new jugi, quits the menu bar app, puts the new `Jugi.app` in place of the old one, and opens it. If the build fails, the old `Jugi.app` stays as it was. The script does not write the `PATH` line a second time.

Your jobs and their runs stay, because jugi keeps them outside the app, in the folder `~/.jugi`. Automatic runs need no step of their own. launchd starts the `jugi` inside `Jugi.app` for each tick, so the next tick uses the new build.

## Turn on automatic runs

A job starts at its scheduled times only while automatic runs are on. They are off until you turn them on.

Click the jugi icon. The panel that opens says "Automatic runs are off" and "Jobs run only when you start them." Click **Turn on**. The notice goes away when automatic runs are on.

In Terminal, this command does the same:

```sh
jugi scheduler on
```

```text
The scheduler is on: launchd runs /Applications/Jugi.app/Contents/MacOS/jugi tick every minute for /Users/you/.jugi. The first tick ran at Fri 2026-12-11 14:33.
```

The command line calls automatic runs *the scheduler*. launchd is the part of macOS that starts programs in the background. From now on, launchd starts a short check by jugi, the *tick*, once a minute, and the tick starts each job whose time has come. Automatic runs do not need the menu bar app. They go on after you quit it.

## Add your first job

This example adds a job that writes a short report at 09:00 on every weekday. Add it in the menu bar or in Terminal. The result is the same.

### Add a job in the menu bar

1. Click the jugi icon in the menu bar to open the panel.
2. Click the plus button at the top of the panel. While the panel has no jobs, it also shows **New job**, which does the same. To add the job under a heading of the panel, click the plus button at the end of that heading instead. The window **New Job** opens.

   <img src="images/new-job-form.png" width="480" alt="The form for a new job">

3. Fill in the form.

   | Field | What to enter |
   | --- | --- |
   | **Name** | The name that the panel shows, such as `Daily report`. |
   | **ID** | A short name for the job in commands and in folder names. jugi makes it from the name, such as `daily-report`. If the name has no letters from a to z and no digits, such as a name in Korean, type an ID yourself. You cannot change the ID later. |
   | **Heading** | The heading that the panel shows the job under, after the jobs already there. **No heading** puts the job after the jobs that have no heading. The form shows this field only for a new job, and only when the panel has [headings](#arrange-the-jobs). The plus button of a heading opens the form with that heading chosen. |
   | **Agent** | `claude` for Claude Code, or `codex` for Codex. `command` runs a shell command instead, as [Run a shell command](#run-a-shell-command) describes. |
   | **Model** and **Effort** | Leave both as they are, and the agent uses its own choice. Otherwise, type a model name that the agent knows, and choose an effort level. |
   | **Repeats** | **Every hour**, **Every day**, **Weekdays**, or **Custom**. For every day and for weekdays, type the **Time** on a 24-hour clock, such as `09:00`. **Custom** takes a cron expression, which [Add a job in Terminal](#add-a-job-in-terminal) explains. The form shows the next run under the schedule. |
   | **Working folder** | The folder that the job runs in. Click **Choose…** to pick it. |
   | **Prompt** | What the agent must do. |

4. Click **Save**. The job appears in the panel with a line such as `Next run tomorrow 09:00 · Not run yet`.
5. To try the job now, open the menu at the end of its row and choose **Run now**. The line changes to `Starting…` and then to `Running for less than a minute`. When the run succeeds, the line ends in `Last run succeeded`. If the run ends as blocked instead, see [Fix a blocked run](#fix-a-blocked-run).

### Add a job in Terminal

The working folder of a job must exist before you add the job. This example uses `~/reports`, a folder named `reports` in your home folder. This command adds the same job:

```sh
jugi add daily-report --name "Daily report" --weekdays 09:00 --cwd ~/reports --prompt "Read this week's notes in the notes folder and write a short report to report.md."
```

```text
Added daily-report. It runs next at Mon 2026-12-14 09:00.
```

`daily-report` is the job's ID. An ID has lowercase letters, digits, and hyphens. The table lists the options that most jobs use:

| Option | What it sets |
| --- | --- |
| `--name` | The name that the panel shows. Without it, the name is the ID. |
| `--daily`, `--weekdays`, `--hourly`, `--cron` | The schedule. Give one of the four. `--daily` and `--weekdays` take a time as `HH:MM`, `--hourly` takes nothing, and `--cron` takes a cron expression. |
| `--agent` | `claude` or `codex`. Without it, the agent is `claude`. |
| `--model`, `--effort` | The model and the effort level of the agent. Without them, the agent uses its own choice. |
| `--cwd` | The working folder. Without it, the job works in the folder where you ran the command. |
| `--prompt`, `--prompt-file` | The prompt as text, or the path of a file that holds the prompt. |
| `--command` | A shell command to run in place of an agent and a prompt. See [Run a shell command](#run-a-shell-command). |
| `--heading` | The name of a [heading](#arrange-the-jobs) of the panel, spelled exactly as you named it. The panel shows the job after the jobs under that heading. Without it, the job shows after the jobs that have no heading. |

When no heading has the name you give with `--heading`, jugi adds no job and lists the headings:

```text
Error: The menu bar panel has no heading named 'Ops'. Its headings are 'SRE' and 'Reports'.
```

jugi also adds no job, and says why, when two headings have the name or the panel has no headings.

A cron expression has five fields: minute, hour, day of the month, month, and day of the week. For example, `30 18 * * 5` is 18:30 on every Friday. [Schedule](reference/files.md#schedule) describes the fields. `jugi add --help` lists every option.

Run the job once to try it. The command waits until the run ends.

```sh
jugi run daily-report
```

```text
Running daily-report with claude as run 20261211T053257Z-7yd5.
Succeeded in 2m 14s: Wrote report.md from the two notes of this week. See what it did with jugi logs daily-report.
```

The sentence after the time is the agent's own summary of the run. `jugi list` shows every job with its status. The status `idle` means that the job waits for its next run.

```sh
jugi list
```

```text
ID            STATUS  NEXT RUN              LAST RUN   AGENT
daily-report  idle    Mon 2026-12-14 09:00  succeeded  claude
```

A first run can also end as blocked, when the agent needs an approval that nobody gives. [Choose what the agent may do](#choose-what-the-agent-may-do) explains why, and [Fix a blocked run](#fix-a-blocked-run) shows what to do.

### Write a prompt for a run that nobody watches

Nobody watches a run, so the agent cannot ask you a question, and you cannot approve an action. Say in the prompt what to read, what to do, and where to put the result.

jugi adds an instruction of its own to every run of an agent. The instruction tells the agent to stop and report when it lacks a login or an approval, and to end with a short summary. jugi shows that summary as the result of the run.

### Choose what the agent may do

Each agent has a setting for what it may do without your approval. In a run, nobody can approve anything. When the agent needs an action that it may not do, it stops, and the run ends as blocked. For a job, you choose that setting with **Permission** under **Advanced** in the form, or with `--permission` in Terminal.

| Agent | What the value sets | Values |
| --- | --- | --- |
| Claude Code | Its permission mode | `acceptEdits`, `auto`, `bypassPermissions`, `manual`, `dontAsk`, `plan` |
| Codex | Its sandbox mode | `read-only`, `workspace-write`, `danger-full-access` |

Without a value, the agent keeps its own setting. A new job has no value, so its first run ends as blocked if the agent needs an approval under that setting. The documentation of each agent says what each value allows. A wider value lets the agent change more without asking, so choose the narrowest value that lets the job finish. [Fix a blocked run](#fix-a-blocked-run) shows how to allow one refused action.

### Run a shell command

A job can run a shell command in place of an agent, such as a script that writes a report. Give the command with `--command` in place of the prompt:

```sh
jugi add cost-report --name "Cost report" --daily 07:00 --cwd ~/reports --command "python3 cost_report.py --post"
```

In the form, choose `command` as the **Agent**, and type the command in the **Command** field, which takes the place of the prompt.

jugi runs the command with `/bin/sh` in the working folder of the job. The command gets the environment variables of your login shell and the variables of the job, as an agent does. It does not get the aliases and functions of your shell, because `/bin/sh` does not read the startup files of your shell. Write each program by its name or its full path, or put the work in a script.

A run succeeds when the command ends with exit code 0, which is how a command says that it worked. The last line that the command printed becomes the summary of the run. Any other exit code ends the run as failed, and the last lines that the command printed say why. `jugi logs cost-report` prints everything that the command printed, its error messages included, in the order that it printed them.

Give a command job a precheck for what it needs, such as a login that expires. When the precheck fails, the command does not start, and the run ends as blocked. jugi then holds the job, as it does for an agent, until you fix the cause and a run succeeds. For example, `aws sts get-caller-identity` fails while the AWS login has expired:

```sh
jugi edit cost-report --precheck "aws sts get-caller-identity"
```

A command job has a schedule, a time limit, runs, and a row in the menu bar, as any job has. It has no model, effort, permission, extra arguments, or conversation to open. A job keeps its kind, so to turn a command job into one that runs an agent, delete it and add it again.

## How runs happen

### At the scheduled times

While automatic runs are on, the tick starts each job at its scheduled times. The times are in the local time of your Mac.

- A Mac that is asleep or off starts nothing. When it wakes, jugi runs a job once if the latest time that the job missed is at most 12 hours old. jugi drops the earlier times that the job missed. **Catch-up window (minutes)** under **Advanced** in the form changes the 12 hours.
- A job has one run at a time. When a run is still going at the next scheduled time, jugi skips that time.
- A paused job and a job that needs attention do not start at their scheduled times.

### When you start a run

**Run now** in the menu of a row starts a run at once, and so does `jugi run` with the job's ID. A run that you start does not change the schedule. You can also start a run of a paused job. While a run of the job is going, jugi skips a second run.

### Stop a run

**Stop run** in the menu of a running row stops the run that is going. The row reads "Stopping…" until the run has ended, and then "Last run was stopped". In Terminal, the command is `jugi stop` with the job's ID:

```sh
jugi stop daily-report
```

```text
Stopped daily-report.
```

jugi asks the agent or the command to end, ends it after 5 seconds when it is still going, and records the run as stopped. A stopped run gets no red mark and no notification. `jugi stop` returns once the run has ended. When the job is not running, it says so. When the run is still going 15 seconds after the stop, `jugi stop` says so and exits with 1, and you can run it again to wait longer. When the menu bar app cannot stop a run, a red banner in the panel says why.

A stop changes nothing else. The job runs at its next scheduled time, and a scheduled run that you stopped does not run again when jugi catches up on missed times. A run that you started with `jugi run` also stops when you press Control-C in its Terminal window.

### Pause and resume a job

**Pause** in the menu of a row stops the automatic runs of the job, and **Resume** starts them again. In Terminal, the commands are `jugi pause daily-report` and `jugi resume daily-report`. A pause does not stop a run that is going, and [Stop a run](#stop-a-run) does. After a resume, the job waits for its next scheduled time. It does not make up for the times that passed during the pause.

### The time limit

jugi stops a run that takes longer than the time limit of the job, which is 60 minutes unless you change it. The run ends as timed out. To change the limit in the menu bar, choose **Edit…** in the menu of the row, and set **Time limit (minutes)** under **Advanced**. In Terminal, use `jugi edit`:

```sh
jugi edit daily-report --timeout-minutes 120
```

To end a run before its time limit, see [Stop a run](#stop-a-run).

### The precheck

A *precheck* is a command that jugi runs before it starts the agent or the command of the job. When the precheck fails, neither starts, and the run ends as blocked. Use a precheck to test what the job depends on. For example, `gh auth status` fails while the GitHub CLI is not logged in, so this command makes it the precheck of a job with the ID `pr-summary`:

```sh
jugi edit pr-summary --precheck "gh auth status"
```

In the form, the field is **Precheck command** under **Advanced**. A precheck has 2 minutes to finish.

## What jugi runs and what it keeps

This part says what a run can reach on your Mac and what jugi writes down about it.

Know these four things about a run:

- The agent works under your account, with nobody to approve what it does. jugi adds no limit of its own to what the agent can read or change. What the agent may do without approval is its own setting, which [Choose what the agent may do](#choose-what-the-agent-may-do) describes. The command of a command job works under your account too, and nothing asks for approval.
- Every run gets the *environment variables* that your shell exports. An environment variable is a named value that a program reads, and many tools take a key or a token from one. Before a run, jugi starts your shell, and the shell reads its startup files, such as `~/.zshrc`, as it does when a Terminal window opens. jugi hands every variable that the shell then exports to the agent or the command, apart from four that only describe the shell. A key that a startup file exports is therefore in reach in every run. [Run environment](reference/files.md#run-environment) lists the steps.
- A job can set variables of its own and add options to the command of the agent. In the form, they are **Environment** and **Extra arguments** under **Advanced**. In Terminal, they are `--env` and `--extra-arg`.
- The precheck of a job is a line of shell. jugi runs it with `/bin/sh` in the working folder of the job, with the same variables as the agent.

jugi writes these things down, in files that it creates for your account alone to read:

- The [`job.json`](reference/files.md#jobsjob-idjobjson) of a job holds its settings, with the values of its variables and its extra options as you typed them.
- The `command.json` of each run holds the command of the agent with every option, or the command of a command job. Of the job's variables, it holds the names and not the values.
- The `events.jsonl` of each run holds everything that the agent printed. That includes each command that it ran, each file that it read or wrote, and what came back. A secret that the agent reads ends up in that file. For a command job, `output.log` holds everything that the command printed.

Keep a secret out of the extra options. They are in `job.json` and in `command.json`, and they go further. macOS shows the options of a running program to every user of the Mac, in the list that `ps` prints. The fix that jugi writes for a blocked Codex run can also repeat them in the `run.json` of the run. If a job needs a secret of its own, make it a variable of the job. The agent gets a variable in its environment and not among its options, so other users do not see its value. jugi writes the value to `job.json` and to no file of a run.

Keep a secret out of the command of a command job for the same reasons. The command is in the job's `prompt.md` and in `command.json`, and `ps` shows it while it runs. Make the secret a variable of the job, and the command finds it in its environment.

jugi deletes `command.json`, `events.jsonl`, and `output.log` with the other logs of a run after 7 days, and the `run.json` of the run after 30 days. The tick does the deleting, so jugi deletes nothing while automatic runs are off. [Where jugi keeps runs, and for how long](#where-jugi-keeps-runs-and-for-how-long) says which runs stay longer and how to change the two numbers. The agents keep records of their own, which jugi never deletes.

To report a security problem in jugi, see [SECURITY.md](../SECURITY.md).

## Read the menu bar

### The icon

The icon has three looks. The picture shows them on a light and on a dark menu bar.

<img src="images/menu-bar-icon.png" width="168" alt="The three looks of the jugi icon">

| Look | Meaning |
| --- | --- |
| The letter ㅈ inside a ring with an arrow, on the left | No job is running, and nothing needs you. |
| The letter under the upper half of the ring, in the middle | At least one job is running. |
| A disc with an exclamation mark, on the right | Something needs you. A job needs attention, the last run of a job failed or timed out, automatic runs are not on while a job is not paused, or jugi cannot read a job's file. |

The exclamation mark wins over the look for a running job.

### The panel

Click the icon to open the panel. It has one row for each job.

<img src="images/panel.png" width="340" alt="The panel with a blocked job at the top and four jobs under two headings">

A row shows a mark, the name of the job, and one line:

| Mark | Example of the line | Meaning |
| --- | --- | --- |
| Orange triangle | `Blocked today 09:00 · Runs are on hold` | The job needs attention. Its last run was blocked, and jugi starts no automatic run of it. |
| Red octagon with a cross | `Next run tomorrow 09:00 · Last run failed (exit code 1)` | The last run failed or timed out. The row shows what went wrong, and jugi still starts the job at its scheduled times. |
| Clock with an arrow | `Running for 12 min` | A run is going. After you choose **Stop run**, the line reads `Stopping…` until the run has ended. |
| Clock | `Next run tomorrow 09:00 · Last run succeeded` | The job waits for its next run. The line also says how the last run ended. |
| Pause sign | `Paused · Last run succeeded` | The job is paused. |

The line names one of these outcomes for the last run: succeeded, failed, timed out, was blocked, was stopped, or ended without a result. Until you arrange the panel, jobs that need attention come first, then running jobs, then waiting jobs by their next run, then paused jobs.

The red mark goes away when a later run succeeds, and when you pause the job, resume it, or change its schedule. A run that was stopped or ended without a result, such as after **Stop run** or Control-C, or when the Mac shut down, gets no red mark.

Above the rows, the panel can show a notice about automatic runs. It shows a red banner when something that you asked for failed. Below the rows, under "jugi could not read some files", it lists each file of a job that it cannot read.

### Arrange the jobs

You can put the jobs in your own order and group them under headings. A *heading* is a short name, such as Reports, above the jobs that follow it. The order and the headings are for the panel only. `jugi list` shows neither.

- To move a job, press its name and drag the row up or down. A line shows where the row will land. Let go to put it there. To leave the row where it was, let go outside the list.
- To add a heading, choose **Add Heading** in [the menu of the panel](#the-menu-of-the-panel). The heading appears at the end of the list with its name selected. Type a name, and press Return.
- To add a new job under a heading, click the plus button at the end of the heading. The form for a new job opens with that heading chosen, and the job shows after the jobs under the heading. In Terminal, `jugi add` does the same with `--heading` and the heading's name, as [Add a job in Terminal](#add-a-job-in-terminal) shows.
- To put a job under a heading, drag its row there. A heading without jobs says "Drag jobs here" under its name, and these words light up when the row will land there. You can also choose **Move to** in the menu of the row, and then the heading, or **No heading**. The job goes after the jobs that are there.
- To move a heading, press its name and drag. Its jobs move with it.
- To rename or delete a heading, click the round button with three dots at the end of the heading, and choose **Rename Heading** or **Delete Heading**. After **Rename Heading**, type the new name and press Return, or press Escape to keep the old name. Deleting a heading keeps its jobs. They stay where they are in the list. When jobs are under the heading, the item reads **Delete Heading…**, and the panel asks first, under the heading, such as "Delete the heading SRE? Its 4 jobs stay and move under Reports." Click **Delete** to delete the heading, or **Cancel** to keep it.

Once you arrange the panel, the rows stay in your order, also the row of a job whose last run failed. A job that needs attention is the exception. Its row shows at the top of the panel, where you cannot drag it, and goes back to its place when the job no longer needs attention. A job that you add later shows after the jobs that have no heading, right above the first heading.

A job that you add under a heading, with the plus button of the heading or with `jugi add --heading`, shows after the jobs under that heading instead.

### The menu of a row

The round button with three dots at the end of a row opens the menu of the row. The menu offers what applies to the job:

| Item | What it does |
| --- | --- |
| **Run now** | Starts a run at once. |
| **Stop run** | Stops the run that is going, as [Stop a run](#stop-a-run) says. |
| **Pause** or **Resume** | Stops or starts the automatic runs of the job. |
| **Edit…** | Opens the form with the settings of the job. |
| **Move to** | Moves the job under another heading, or to the jobs that have no heading. The panel offers it while it has headings. |
| **Open last conversation in Terminal** | Opens the conversation of the newest run that has one, so that you can read it and go on with the agent. The item names the app that opens the conversation, which is one of [the settings](#change-the-settings-of-the-menu-bar-app). |
| **Copy command to open last conversation** | Copies a command that opens the same conversation when you paste it into any terminal app. |
| **Show last run in Finder** | Shows the folder that holds the files of the newest run. |
| **Show what went wrong** | Explains the last run when it did not succeed. See [In the menu bar](#in-the-menu-bar). |
| **Delete…** | Removes the job and its run records after you confirm. |

While a job runs, its menu offers **Stop run** in place of **Run now**, and no **Delete…**.

### The menu of the panel

The round button with three dots at the top of the panel opens the menu of the panel:

| Item | What it does |
| --- | --- |
| **Add Heading** | Adds a heading at the end of the list and lets you type its name. See [Arrange the jobs](#arrange-the-jobs). |
| **Open jugi folder** | Opens the folder `~/.jugi`, where jugi keeps your jobs and their runs, in the Finder. |
| **Settings…** | Opens the window with the settings of the menu bar app, which [Change the settings of the menu bar app](#change-the-settings-of-the-menu-bar-app) describes. |
| **Turn off automatic runs** | Turns automatic runs off. The menu hides the item while they are off. |
| **Quit jugi** | Closes the menu bar app. Automatic runs go on, and so does a run that is going. |

## Fix a blocked run

A run ends as blocked when the agent cannot go on without you. jugi then holds the job. It starts no automatic run of the job until the hold ends. The icon changes to the exclamation mark, and the row of the job shows a box, as in the picture of the panel:

- A headline says what blocked the run, such as "GitHub CLI: login needed".
- An explanation follows. It is the agent's own summary, or what the precheck printed.
- A fix follows when jugi knows one, such as "Log in with claude auth login, or run claude and use /login."
- **Show more** shows the whole text when the box cuts it short.
- **Run again** starts a new run.

To fix the job, do these steps:

1. Read the box, and do what the fix or the explanation says. In the picture, the explanation says to run `gh auth login`.
2. Click **Run again**.
3. Wait for the run to end. When it succeeds, the box goes away, and the job runs on its schedule again. When it is blocked again, the box shows the new block.

The hold also ends when you pause the job, resume it, or change its schedule.

In Terminal, `jugi list` shows the same job with the status `needs attention`:

```sh
jugi list
```

```text
ID            STATUS           NEXT RUN              LAST RUN                                AGENT
daily-report  idle             Mon 2026-12-14 09:00  succeeded                               claude
pr-summary    needs attention  -                     blocked on GitHub CLI (authentication)  claude
```

`jugi show pr-summary` prints the explanation and the fix, where you can copy a command that the fix names. After you fix the cause, run the job again:

```sh
jugi run pr-summary
```

```text
Running pr-summary with claude as run 20261211T053303Z-fzv8.
Succeeded in 1m 48s: Wrote summary.md with the 3 open pull requests. See what it did with jugi logs pr-summary.
```

### What blocks a run

| Headline | Cause | What to do |
| --- | --- | --- |
| `Claude Code: login needed` or `Codex: login needed` | The agent itself is logged out. jugi checks that before it starts the agent. | Log in with `claude auth login` or `codex login`. |
| `GitHub CLI: login needed`, or the same with another name | A tool that the agent uses needs a login. | Log in to that tool, as the explanation says. For an MCP server, which gives Claude Code more tools, the fix names the command, such as `claude mcp login linear`. |
| `Claude Code permissions: permission needed`, or the same with another name | The agent refused an action that needs approval. | The fix gives a `jugi edit` command that allows that action for the job. Run it in Terminal. For Codex, the fix says which permission value the job needs. |
| `Precheck failed` | The precheck command of the job failed. | Read what the precheck printed. **Show more** shows all of it, and the command. |
| `Blocked by <name>` | Something else stopped the agent. | Read the explanation. |

## See what a run did

### In the menu bar

The line of a row says how the last run ended. The menu of the row shows more:

- **Show what went wrong** opens a box in the row when the last run failed, timed out, was stopped, was blocked, or ended without a result. The box has a headline, such as "Timed out", an explanation, a fix when jugi knows one, and the time when the run ended. **Hide what went wrong** closes the box. When the row has the red mark, the box is open already. After you close it, it opens by itself again for the next run that fails or times out. A job that needs attention does not offer the item, because its row shows the block already.
- **Open last conversation in Terminal** shows each step of the agent in a terminal window.
- **Show last run in Finder** shows the files of the run.

### In Terminal

`jugi runs` lists the runs of a job, newest first:

```sh
jugi runs daily-report
```

```text
RUN                    TRIGGER  STARTED               TOOK    OUTCOME
20261211T053257Z-7yd5  manual   Fri 2026-12-11 14:32  2m 14s  succeeded: Wrote report.md from the two notes of this…
An outcome that ends in … is cut short. Run jugi logs daily-report <run> to read it in full.
```

The trigger is `manual` for a run that you started, and `scheduled` for a run that started at a scheduled time. `jugi logs` prints what the agent did in the newest run, or what the command of a command job printed. To print another run, add its ID from the first column.

```sh
jugi logs daily-report
```

```text
Run 20261211T053257Z-7yd5 of daily-report, manual, started Fri 2026-12-11 14:32: succeeded: Wrote report.md from the two notes of this week.

I will read this week's notes and write the report.
> Bash: ls notes
> Write: report.md
Result: completed: Wrote report.md from the two notes of this week.
```

Three more commands show a job and its runs:

| Command | What it does |
| --- | --- |
| `jugi show daily-report` | Prints the settings of the job, its prompt, and its newest runs. |
| `jugi stats` | Prints one line for each job: the number of runs, how long they take, and the disk that the records take. It also prints the tokens and the cost that the agent reported. Tokens are the units in which an agent counts the text that it reads and writes. |
| `jugi open daily-report` | Continues the conversation of the newest run with the agent, in this Terminal window. |

### Where jugi keeps runs, and for how long

jugi keeps everything in the folder `~/.jugi`, where `~` is your home folder. Each run has a folder of its own, `~/.jugi/runs/<job-id>/<run-id>`, with these files:

| File | What it holds |
| --- | --- |
| `run.json` | The record of the run: when it started and ended, how it ended, and the summary. |
| `command.json` | The command with which jugi started the agent or the command of a command job. |
| `events.jsonl` | What the agent did, as the agent wrote it. |
| `stderr.log` | The error messages of the agent. |
| `output.log` | Everything that the command of a command job printed, its error messages included. |
| `precheck.log` | What the precheck printed. |

Once a day, jugi deletes what is old:

- After 7 days, it deletes the logs of a run, which are all its files except `run.json`. `jugi logs` can then no longer print what the run did.
- After 30 days, it deletes the run. `jugi runs` and `jugi stats` then no longer count it.

**Keep logs (days)** and **Keep history (days)** under **Advanced** in the form change the two numbers for a job. jugi keeps the last run of a job, whatever its age. It also keeps the logs of the run that a job needs attention for. The tick does the deleting, so jugi deletes nothing while automatic runs are off.

Each agent also keeps its own record of each conversation, Claude Code under `~/.claude` and Codex under `~/.codex`. jugi never deletes those records. [Records that the agents keep](reference/files.md#records-that-the-agents-keep) says where they are and how long each agent keeps them.

## Change or delete a job

To change a job in the menu bar, choose **Edit…** in the menu of its row. The window **Edit Job** opens with the settings of the job. Change what you want, and click **Save**. The ID cannot change.

**Advanced** in the form holds the settings that most jobs leave alone:

| Field | What it sets | Option in Terminal |
| --- | --- | --- |
| **Precheck command** | [The precheck](#the-precheck) | `--precheck` |
| **Time limit (minutes)** | [The time limit](#the-time-limit) | `--timeout-minutes` |
| **Catch-up window (minutes)** | How late a missed run may still start | `--catch-up-minutes` |
| **Keep history (days)** | How long jugi keeps a run | `--history-days` |
| **Keep logs (days)** | How long jugi keeps the logs of a run | `--log-days` |
| **Permission** | [What the agent may do](#choose-what-the-agent-may-do) | `--permission` |
| **Environment** | Variables that the job sets for the agent or the command, one `KEY=VALUE` on each line | `--env` |
| **Extra arguments** | More options for the command of the agent, one on each line. Keep a secret out of them, as [What jugi runs and what it keeps](#what-jugi-runs-and-what-it-keeps) explains. | `--extra-arg` |

In Terminal, `jugi edit` takes the options of `jugi add`, except `--heading`. To move a job under another heading, use **Move to** in the menu of its row. This command changes the schedule:

```sh
jugi edit daily-report --cron "30 18 * * 5"
```

```text
Updated daily-report. It runs next at Fri 2026-12-11 18:30.
```

To delete a job in the menu bar, choose **Delete…** in the menu of its row. The row asks whether to delete the job and its run records, and **Delete** confirms. In Terminal, the command is `jugi rm`:

```sh
jugi rm pr-summary
```

```text
Removed pr-summary and its runs.
```

jugi does not delete a job while it runs. Stop the run first, as [Stop a run](#stop-a-run) says.

## Change the settings of the menu bar app

`Jugi.app` has three settings, in a window of their own. To open it, click the round button with three dots at the top of the panel, and choose **Settings…**. The window **jugi Settings** opens.

| Setting | What it does |
| --- | --- |
| **Notifications** | Lets `Jugi.app` post a notification when a run blocked a job, when a run failed or timed out, and when automatic runs stopped working and stayed that way for 2 minutes. It is on until you turn it off. |
| **Start at login** | Has macOS open `Jugi.app` each time you log in. It is off until you turn it on. Automatic runs do not depend on it. |
| **Open conversations in** | Chooses the terminal app in which jugi opens a conversation. It lists the terminal apps on your Mac that can open one. The first entry starts with **Same as macOS** and names the app that macOS itself uses, which is Terminal unless you changed it. |

A notification about a blocked run shows the name of the job and what blocked the run, such as "GitHub CLI: login needed". A notification about a run that failed or timed out shows the name of the job and the headline of the box that says what went wrong, such as "Failed with exit code 1" or "Timed out". jugi posts once for each such run. A run that was stopped or ended without a result posts no notification. Click a notification to open the panel.

macOS has a say in the first two settings. It asks whether jugi may show notifications the first time that jugi has one to post. If macOS does not allow them, the window has no switch for **Notifications**. In its place, it says "macOS does not allow jugi's notifications. Allow them in System Settings > Notifications > Jugi." While macOS waits for you to allow **Start at login**, the switch is on, and the window says "Allow Jugi under Login Items in System Settings > General." The button **Open Login Items** next to that line opens that page of System Settings.

When jugi cannot change a setting, the window says why in red under that setting.

## Fix other problems

Start with `jugi doctor`. It checks that jobs can start by themselves, and it prints one line for each check:

```sh
jugi doctor
```

```text
ok  scheduler    launchd runs /Applications/Jugi.app/Contents/MacOS/jugi tick every minute. The last tick was at Fri 2026-12-11 14:33.
ok  environment  Runs read the environment of your login shell with /bin/zsh -l -i.
ok  command      cost-report: would start /bin/sh. A command job has no login to check.
ok  claude       daily-report, pr-summary: would start /Users/you/.local/bin/claude, whose login check does not say it is logged out.
ok  jobs         No job needs attention.
```

A line that starts with `FAIL` names a problem and what fixes it. `jugi scheduler status` prints more about automatic runs.

| What you see | What to do |
| --- | --- |
| The panel says "Automatic runs are off". | Click **Turn on**, or run `jugi scheduler on`. |
| The panel says "Automatic runs are not working". | Click **Repair** when the notice has that button. Otherwise, do what the notice says. `jugi scheduler status` prints the same problem with its fix. One cause is a `Jugi.app` that moved to another folder. |
| A job did not start at its scheduled time. | Check that the Mac was awake, that automatic runs are on, and that the job is not paused and does not need attention. `jugi tick --dry-run` prints for each job whether the tick would start it now. |
| A run failed, and the message says "claude is not on the PATH of your login shell." | jugi looks for the agent in the folders that the startup files of your shell put on `PATH`. Add the folder of the agent there, then run `jugi doctor`. |
| A run failed, and the message says that the working folder does not exist. | Create the folder, or choose another folder with **Edit…**. |
| The panel lists a file under "jugi could not read some files". | Do what the line says. For a file that is not valid JSON, the line says "Fix the file by hand, or remove it." |
| No notification appears. | Only `Jugi.app` posts notifications, so it must be open. Check that notifications are on, and that macOS allows them, as [Change the settings of the menu bar app](#change-the-settings-of-the-menu-bar-app) describes. |
| Terminal does not find `jugi`. | Open a new Terminal window. If Terminal still does not find it, run `scripts/install.sh` again in the `jugi` folder. The script writes the `PATH` line that [Install jugi](#install-jugi) shows when `~/.zshrc` does not have it. |

## Remove jugi

1. Turn off automatic runs. Choose **Turn off automatic runs** in the menu of the panel, or run this command:

   ```sh
   jugi scheduler off
   ```

   ```text
   The scheduler is off for /Users/you/.jugi.
   ```

2. If you turned on **Start at login**, turn it off. [Change the settings of the menu bar app](#change-the-settings-of-the-menu-bar-app) says where it is.
3. Choose **Quit jugi** in the menu of the panel.
4. Move `Jugi.app` from your Applications folder to the Trash.
5. Delete your jobs and their runs. To keep them, skip this step.

   ```sh
   rm -rf ~/.jugi
   ```

6. Delete the files that the menu bar app keeps for itself.

   ```sh
   rm -rf ~/Library/Application\ Support/io.github.dc7303.jugi.menu
   ```

7. Remove the line that the install script added to `~/.zshrc`, the line that names `/Applications/Jugi.app/Contents/MacOS`. This command opens the file in TextEdit:

   ```sh
   open -e ~/.zshrc
   ```

8. Delete the `jugi` folder that holds the source.

The agents keep their own records of the conversations in `~/.claude` and `~/.codex`. Removing jugi does not delete them.
