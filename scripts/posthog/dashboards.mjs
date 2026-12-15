// Print historical PostHog queries locally. No credentials, data files or network client.
import { pathToFileURL } from "node:url";
import { parseArgs } from "node:util";

export function dashboards(channel = "stable") {
  if (channel !== "stable" && channel !== "preview") throw new Error("Unknown release channel");
  const desktop = `FROM events WHERE properties.platform = 'desktop'
    AND properties.analytics_schema IS NULL
    AND properties.environment = '${channel === "stable" ? "prod" : "preview"}'
    AND properties.release_channel = '${channel}'`;
  // Earlier desktop IDs could identify either accounts or installations. Keep those totals separate.
  const mac = `${desktop} AND startsWith(distinct_id, 'mac:')`;
  // These event keys were recorded before the current schema. Renaming them would hide retained data.
  const use = "event IN ('voice_input_used', 'voice_task_used')";
  const activity = [
    {
      name: "Daily use",
      description:
        "Delivered dictations and submitted requests by day. Submission does not imply completion.",
      sql: `SELECT toDate(timestamp) AS day, countIf(event = 'voice_input_used') AS dictations,
        countIf(event = 'voice_task_used') AS requests
      ${mac} AND ${use} GROUP BY day ORDER BY day`,
    },
    {
      name: "Active installations",
      description: "Distinct anonymous installations with feature use in each calendar month.",
      sql: `SELECT toStartOfMonth(timestamp) AS month, uniqExact(distinct_id) AS active_installations
      ${mac} AND ${use} GROUP BY month ORDER BY month`,
    },
    {
      name: "Launches by release",
      description: "Launch counts and installation counts by version and launch kind.",
      sql: `SELECT properties.app_version AS version, properties.launch_kind AS launch_kind,
        count() AS launches, uniqExact(distinct_id) AS installations
      ${mac} AND event = 'app_launched'
      GROUP BY version, launch_kind ORDER BY max(timestamp) DESC`,
    },
    {
      name: "Setup and permissions",
      description:
        "Observed setup completions and microphone decisions. Permission prompts can repeat.",
      sql: `SELECT event, properties.result AS decision, count() AS observations,
        uniqExact(distinct_id) AS installations
      ${mac} AND event IN ('onboarding_completed', 'permission_resolved')
      GROUP BY event, decision ORDER BY observations DESC`,
    },
  ];
  const tasks = [
    {
      name: "OpenHoot task submissions by release",
      description:
        "Requests submitted and distinct installations that submitted one. A request can produce zero or multiple tasks.",
      sql: `SELECT properties.app_version AS version, count() AS requests,
        uniqExact(distinct_id) AS installations
      ${mac} AND event = 'voice_task_used'
      GROUP BY version ORDER BY max(timestamp) DESC`,
    },
    {
      name: "Agent readiness checks",
      description:
        "Outcomes of repeated checks by agent. A ready check does not establish execution success.",
      sql: `SELECT properties.executor AS agent, properties.result AS outcome,
        count() AS checks, uniqExact(distinct_id) AS installations
      ${mac} AND event = 'executor_check_finished'
      GROUP BY agent, outcome ORDER BY checks DESC`,
    },
    {
      name: "Agent check duration",
      description:
        "Milliseconds spent checking availability, including failed checks. This excludes task execution.",
      sql: `SELECT properties.executor AS agent, count() AS checks,
        round(quantile(0.5)(toFloat(properties.duration_ms))) AS p50_ms,
        round(quantile(0.95)(toFloat(properties.duration_ms))) AS p95_ms
      ${mac} AND event = 'executor_check_finished' AND properties.duration_ms IS NOT NULL
      GROUP BY agent ORDER BY checks DESC`,
    },
    {
      name: "Result views by surface",
      description:
        "User-initiated opens on the island, in the main window or in a result window. Repeat views are included.",
      sql: `SELECT properties.surface AS surface, count() AS views,
        uniqExact(distinct_id) AS installations
      ${mac} AND event = 'result_viewed'
      GROUP BY surface ORDER BY views DESC`,
    },
  ];
  const quality = [
    {
      name: "Recording duration",
      description:
        "Recording length in milliseconds by source and stop reason. This includes speaking time.",
      sql: `SELECT properties.source AS source, properties.reason AS reason, count() AS recordings,
        round(quantile(0.5)(toFloat(properties.duration_ms))) AS p50_ms,
        round(quantile(0.95)(toFloat(properties.duration_ms))) AS p95_ms
      ${mac} AND event = 'capture_finished' AND properties.duration_ms IS NOT NULL
      GROUP BY source, reason ORDER BY recordings DESC`,
    },
    {
      name: "Speech recovery",
      description: "Recovery attempts and affected installations by outcome.",
      sql: `SELECT properties.outcome AS outcome, count() AS attempts,
        uniqExact(distinct_id) AS installations
      ${mac} AND event = 'speech_recovery_finished'
      GROUP BY outcome ORDER BY attempts DESC`,
    },
    {
      name: "Reliability by release",
      description: "A crash can also produce an unclean exit. Read each category separately.",
      sql: `SELECT properties.app_version AS version, event,
        count() AS occurrences, uniqExact(distinct_id) AS installations
      ${mac} AND event IN ('app_crash_reported', 'app_unclean_exit_detected', 'helper_unexpected_exit')
      GROUP BY version, event ORDER BY max(timestamp) DESC`,
    },
    {
      name: "Archive coverage",
      description:
        "Retained counts and date range. Only the mac group contributes to the other charts.",
      sql: `SELECT if(startsWith(distinct_id, 'mac:'), 'mac', 'other_format') AS id_format, event,
        count() AS samples, min(timestamp) AS first_seen, max(timestamp) AS last_seen
      ${desktop} AND (${use} OR event IN ('app_launched', 'onboarding_completed', 'permission_resolved',
        'executor_check_finished', 'result_viewed', 'capture_finished', 'speech_recovery_finished', 'app_crash_reported',
        'app_unclean_exit_detected', 'helper_unexpected_exit'))
      GROUP BY id_format, event ORDER BY last_seen DESC`,
    },
  ];
  return [
    { name: `OpenHoot archive · Product · ${channel}`, tiles: activity },
    { name: `OpenHoot archive · Tasks and agents · ${channel}`, tiles: tasks },
    { name: `OpenHoot archive · Reliability · ${channel}`, tiles: quality },
  ];
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { values } = parseArgs({ options: { channel: { type: "string" } } });
  console.log(JSON.stringify(dashboards(values.channel), null, 2));
}
