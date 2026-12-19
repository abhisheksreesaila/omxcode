# omxplorer Server: publish an investigation, run it next to the data

Status: approved
<!-- Approved 2026-12-18 by owner (autopilot authorization). Framework additions from owner: fast compressed canvas transport (WebCodecs H.264/NVENC + libx264 fallback, no MJPEG bottleneck) and a small non-omxplorer framework proof prototype so foundations stay general. -->

## Why
- **In one sentence:** the free desktop app is where one person investigates; a server the team hosts itself is where the data is, where the work runs, and where others open the result. (Power BI Desktop and its service; Alteryx Designer and Server.)
- **Why now:** investors and posts ask for a live link, not a download, and a team can't share what it found today.
- **The first reason a team installs it:** their robot logs and video are too big for laptops.

## Who
- **First:** a robot-learning team with runs on one shared machine, often with a GPU. (assumed: 3 to 20 people)
- **The moment:** someone finds why a run failed and wants the others to see it and check it.
- **Today:** a viewer, an export, a Python script, a screenshot in chat.

## What it does
**Core job:** open the same investigation on any screen, with the work done where the data is.

1. **Save everything.** One file holds the whole investigation: every table, video, document, link, question, chart and the board, with the edits made to them. Data is named by its place inside a data folder, so the same file opens on another machine that has that folder. Small data can travel inside the file. Today Save keeps only the main sheet with its edits, charts and report.
2. **Serve the data folder.** One command on the machine that holds the runs. The team opens omxplorer in a browser there, works on the big data in place, on that machine's GPU when it has one, and saves investigations there.
3. **Share and publish.** Any saved investigation gets a link, which opens as the same live board, not a picture. The desktop can send one too: data already in the server's folder is matched by name, small files go along, and anything missing is listed before it's published.

They ship in that order, each useful alone.

**Opening a link:** anyone with it can look, play, filter and ask. The original never changes; they can save a copy.
**Working on the server and publishing:** needs the server's access key, given to the team. No accounts and no Google sign-in in this version. (assumed)

**Next, if a pilot asks:** Connect, the desktop app asking questions of data on the server. Until then big data is worked on in the browser.

**Not in this version:** editing one board together, schedules, single sign-on, detailed permissions, audit log, billing, our own hosted service, copying large data between machines, Windows.

## Look and feel
- Calm, immediate, the same app. (assumed)
- The screen that matters most: the opened link. The board as its author left it, the answer in view, within a few seconds, no sign-in. Phone and desktop together. (assumed)
- Design as omxplorer has it now; no new style.

## How we'll know it worked
- **Done means:** on a clean Linux machine holding a data folder, one command starts the server. Someone with the key opens a table too big for their laptop in the browser, finds the failed run and shares a link. A second person opens the link with no key, gets the same answers, asks their own question and saves a copy that opens. Then the failed-shirt investigation is published from a desktop and opens the same way.
- **It's working when** one robotics team, on its own data, has someone other than the author open a link and ask something. (assumed)

## The demo meanwhile
- It stays as it is, on CPU; marketing carries on and doesn't wait for the server.
- When Publish works, the demo is moved onto the server product. A GPU comes when the demo has data big enough to need one.

## Decisions and trade-offs
- **Desktop first, server second.** Pro: a free tool people already run. Con: two things to keep working alike.
- **Move the work, not the data.** Pro: fits robot data. Con: for now big data is worked on in the browser, not the desktop app.
- **The server before the link, and Connect later** (changed after Carbon's second opinion). Pro: a desktop can't open data too big for it, so a file pointing at that data had nowhere to come from; the browser on the data machine solves it with the app we have. Con: the desktop and big data meet only when Connect is built.
- **Anyone with the link can open it.** Pro: the fastest way to share. Con: a leaked link leaks that investigation's data. So links can't be guessed, can be switched off and can expire, the publisher is told before publishing, and a team can keep the server inside its own network.
- **Explore and save a copy; no editing together.** Pro: nobody breaks anyone's work. Con: two people can't work on one board at once.
- **Everything MIT; what we charge for is decided after the pilots.** Pro: no guessing. Con: no firm answer yet when an investor asks how it makes money. Working answer: companies would pay for sign-in, permissions and audit, as with Grafana and Metabase.
- **Built in parallel with marketing, before a pilot asks for it.** Pro: momentum. Con: we may guess wrong, so a real team tries Publish before company features are built.

## Risks
- **Riskiest assumption:** a robotics team will run a server from a one-person company. Cheapest test: offer Publish to the first pilot as soon as it works.
- **One crash ends everyone's session**, and the app answers one call at a time, so about 12 people playing video at once is the smooth limit. Fine for one team, not for a company.
- **The public demo's limits don't fit a team** (3 tabs per office address, single SELECTs, no scripts or documents). People with the key get the whole app; someone with only a link keeps tight limits on what they can open and how much they can ask.
- **The server shows one set of data at one address today.** Links per investigation are new work in the web host.
- **A link opens real customer data on a live query engine.** This work is treated as `Risk: high`: the security auditor reviews serving and sharing. Outside the team's own network it needs HTTPS in front.

## Open questions
- None that block Save. Connect gets its own brief.
