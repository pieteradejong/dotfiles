# Backups as Airflow-style DAGs

The backup jobs on this Mac are drawn as [Apache Airflow](https://airflow.apache.org/)-style DAGs
in the **DAGs** view of the control room's Flows tab (`control-room open flows`, then DAGs; drawn
on request). This is a picture and nothing more. launchd is still the scheduler, each job still runs
its own script, and nothing on the page starts or retries a task. Why it is built this way, and why
there is no real Airflow yet: [design-decisions.md D114](design-decisions.md).

## Where things live

| What | Where | Public? |
|---|---|---|
| The DAG definitions: tasks, upstream edges, trigger rules, pools, datasets | `private/registers/flows.json`, its `dags` section | No: it names targets, destinations and paths |
| The code that reads job results and draws the graphs | `scripts/app/flows_dags.py`, imported by `scripts/app/flows.py` | Yes, and it holds no private data |
| Tests | `scripts/test-flows-dags.py` (`./test.sh dags`), invented fixtures only | Yes |
| The page | the control room's Flows tab, `127.0.0.1:8750/flows` (behind its token, no external URL; no file, D125) | No: local only |

## Airflow terms, mapped to this Mac

| Airflow | Here |
|---|---|
| Scheduler | launchd. Each DAG names its agent label and cron-style schedule; `catchup` is yes where launchd runs a missed slot on wake |
| DAG | One backup job: the nightly docs backup, sync on save for notes, the messages archive, the GitLab mirror, the S3 media upload |
| DAG run | One run of that job's script, e.g. one `backup_docs.py --execute` |
| Task / task instance | One step of the script, e.g. one rclone target's sync, then its check |
| Operator | What kind of step it is: `RcloneSyncOperator`, `RcloneCheckOperator`, `NotesByteCheckOperator`, `BashOperator`, `PythonOperator`, `S3UploadOperator`, `NotifyOperator`, `FileSensor` |
| Trigger rule | When a step runs. `all_success` (default), `none_failed` (a skipped step does not stop the chain), `all_done` (reports and logs run whatever happened), `one_failed` (notify) |
| Pool | A lock shared by tasks, e.g. one target's `flock`, which the nightly run and sync on save both take |
| Connection (`conn_id`) | The rclone remote, GitHub, GitLab or S3 a task talks to |
| Dynamic task mapping | The GitLab mirror's per-repo push: one task mapped over every repo, failed if any repo failed |
| Dataset | A folder one job writes and another reads, e.g. the messages job's daily logs, which the docs backup uploads |
| XCom / task state | Each job's own result files: the backup reports, the messages daily log, the mirror's run log, the upload log |
| Graph view / Grid view | The tab draws both: the latest run's graph, and the last 14 runs as a grid |

Task states use Airflow's names: `success`, `failed`, `upstream_failed`, `skipped`, `no_status`,
plus `planned` for a step that is not wired up yet. Each state has its own colour and its own
symbol (✓ ✗ ⊘ ▷ ○ ◇). A reader sets the states its files show. The rest are inferred by trigger
rule: a step that ran means its upstreams succeeded, and a failure marks the steps below it
`upstream_failed`.

## The shape of each DAG

These diagrams only show the shape, with generic names. The page has the full graph with live
states, including the family subset targets, which appear here only as a placeholder.

```mermaid
flowchart LR
  pre[rclone_listremotes] --> s1[docs.sync] --> c1[docs.check]
  pre --> s2[convos.sync] --> c2[convos.check]
  pre --> s3[notes.sync] --> c3[notes byte check]
  pre --> sf["family subsets .sync (×N)"] --> cf[".check (×N)"]
  pre --> so[onedrive.sync] --> co[onedrive.check]
  dl[build_dev_list] --> sd[dev.sync]
  pre --> sd --> cd[dev.check]
  c3 --> ln[log_notes]
  c1 & c2 & cf & co & cd & ln -->|all_done| rep[write_report]
  c1 & c2 & c3 & cf & co & cd -->|one_failed| ntf[notify_on_failure]
```

```mermaid
flowchart LR
  g1[originals_guard_before] --> doc[doctor] --> disk[free_disk_check] --> a["archive.* (one per source)"]
  a -->|none_failed| v[verify] --> l[ledger] --> g2[originals_guard_after]
  g2 -->|all_done| dlog[daily_log] -->|all_done| aa[access_audit]
  g2 -.->|planned| rb[restic_backup] -.-> rc[restic_check]
```

```mermaid
flowchart LR
  lr[list_repos] --> cc[canary_commit] --> mr["mirror_repo [mapped over repos]"]
  mr -->|all_done| cr[canary_restore] -->|all_done| wr[write_report]
```

The sync-on-save DAG is `fswatch_batch → notes.sync → notes.check → write_report`. The media DAG
is `convos_to_s3 → media_to_s3 → summary`, started by hand, and `media_to_s3` runs even when the
convos step fails.

## Keeping it true

- When a job's steps change, update its DAG in the catalog in the same session.
- For the nightly docs backup, the tab compares the DAG with the keys of `TARGETS` in
  `backup_docs.py`. A target added on one side only shows as a ⚠ drift line.
- A catalog mistake, such as an unknown upstream, a cycle or an unknown trigger rule, shows as a
  ✗ line on that DAG, and its graph is not drawn.
- Whether to run these DAGs for real, with Airflow or an Airflow-shaped runner, is an open
  question in `TODO.md` (D114).
