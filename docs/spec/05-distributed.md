# 5. Distributed jobs

In distributed mode the host does not wait for the renderer. Instead it shows a job list.

- **[O]** `jobs.xml` in the jobs directory has the form `<jobs><job guid="…">…</job></jobs>`.
  If the file is malformed, the host reports "is not a valid jobs file".
- **[O]** Each job directory holds `job.xml`, with `status`, `progress`, `start`, `finish`,
  `level`, `started` and `setup`. `status` is one of `Unknown`, `Starting`, `Running`,
  `Paused`, `Done`, `Aborting`, `Aborted`, `Failed`.
- **[O]** To resubmit a job, the host runs `cmd /c <jobdir>\resubmit.bat`. To abort it, it runs
  `cmd /c <jobdir>\abort.bat`. **The renderer side creates these scripts.**
- **[O]** The host shows a job's creation date, export time, bake time and id. **[I]** It reads
  them from `job.xml`.
- **[O]** Removing a job deletes it from disk, after the host asks for confirmation.

**[I]** In the original product the queue itself, and the scheduling across machines, belonged
to the renderer and not to the host. Bear can implement the files with a local queue first.
