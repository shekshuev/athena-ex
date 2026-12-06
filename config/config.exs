# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :athena,
  ecto_repos: [Athena.Repo],
  generators: [timestamp_type: :utc_datetime]

# Everything is stored and compared in UTC. The app timezone defines where a
# "day"/"week" starts for server-side logic (daily challenges, weekly rollups,
# cron) and is the display fallback when the browser hasn't reported its own.
config :athena, :app_timezone, "Europe/Moscow"

config :elixir, :time_zone_database, Tz.TimeZoneDatabase

# Configure the endpoint
config :athena, AthenaWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: AthenaWeb.ErrorHTML, json: AthenaWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Athena.PubSub,
  live_view: [signing_salt: "TXlRIble"]

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :athena, Athena.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  athena: [
    args:
      ~w(js/app.js --bundle --target=es2015 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  # `trace`/`user`/`lv`/`route` are set by AthenaWeb.Hooks.Trace and
  # AthenaWeb.Plugs.Trace, and are what makes one request's lines greppable.
  metadata: [:request_id, :trace, :user, :lv, :route]

# Keys whose values are replaced with "[FILTERED]" wherever parameters are
# logged - by Phoenix for HTTP requests, and by AthenaWeb.Hooks.Trace for
# LiveView events, which both go through `Phoenix.Logger.filter_values/1`.
# Matching is by substring on the key, so "password" also covers
# "password_confirmation" and "current_password". Phoenix's own default is
# just ["password"], which is not enough once tracing runs in production.
config :phoenix, :filter_parameters, [
  "password",
  "recovery_code",
  "credential",
  "token",
  "secret",
  "api_key",
  "authorization",
  "cookie",
  "code_verifier"
]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

config :wax_, update_metadata: false

config :flop, repo: Athena.Repo

# ExAws (S3/MinIO) defaults to :hackney, but per this project's guidelines
# we use Req for HTTP everywhere. Also sidesteps a real hackney bug
# (`hackney:test_host_cidr/2` has no clause for a 1-element address list -
# github.com/benoitc/hackney/blob/1.25.0/src/hackney.erl#L793) that crashes
# every ExAws request, including the test bucket check in
# test/test_helper.exs, whenever NO_PROXY/no_proxy contains a CIDR entry
# (e.g. auto-injected by WSL2 or a VPN client) - previously worked around by
# unsetting those env vars before running mix.
config :ex_aws, http_client: ExAws.Request.Req

config :mime, :types, %{
  "video/x-matroska" => ["mkv"],
  "video/x-msvideo" => ["avi"],
  "audio/flac" => ["flac"],
  "audio/mpeg" => ["mp3"],
  "audio/wav" => ["wav"],
  "application/x-rar-compressed" => ["rar"],
  "application/x-7z-compressed" => ["7z"],
  "text/x-python" => ["py"],
  "text/x-c++src" => ["cpp"],
  "text/x-csrc" => ["c"],
  "text/x-chdr" => ["h"],
  "text/javascript" => ["js"],
  "text/typescript" => ["ts"],
  "text/markdown" => ["md"],
  "text/csv" => ["csv"],
  "application/json" => ["json"]
}

config :mime, :extensions, %{
  "gift" => "text/plain",
  "rar" => "application/x-rar-compressed",
  "py" => "text/x-python",
  "cpp" => "text/x-c++src",
  "c" => "text/x-csrc",
  "h" => "text/x-chdr",
  "js" => "text/javascript",
  "ts" => "text/typescript",
  "md" => "text/markdown",
  "json" => "application/json"
}

config :athena, Athena.Execution.Worker, timeout: 60_000
config :athena, Athena.Execution.TestWorker, timeout: 60_000

config :athena, Athena.Execution.SqlRunner,
  url: "ecto://postgres:postgres@localhost:5432/postgres",
  # Byte limits apply to JSON after SqlValue conversion, independently per query.
  # Streaming bounds rows per fetch, not the size of an individual decoded value.
  max_result_rows: 5_000,
  max_result_bytes: 2 * 1024 * 1024,
  max_row_bytes: 64 * 1024,
  max_cell_bytes: 16 * 1024,
  stream_max_rows: 100

# Explicit grants for newly created ClickHouse sandbox users. External-source,
# Distributed, Replicated and Shared engines are intentionally absent.
config :athena, Athena.Execution.Database.ClickHouse, allowed_table_engines: ~w(
    Memory
    MergeTree ReplacingMergeTree SummingMergeTree AggregatingMergeTree
    CollapsingMergeTree VersionedCollapsingMergeTree CoalescingMergeTree GraphiteMergeTree
    Log TinyLog StripeLog
    Null Set Join
  )

config :athena, Athena.Engagement,
  default_expected_seconds: nil,
  default_fast_ratio_threshold: 0.4,
  histogram_buckets: 10,
  histogram_max_seconds: 1200,
  min_sample_size_for_percentile: 15,
  block_stats_idle_timeout_minutes: 30,
  min_scroll_percent_for_text: 70,
  paste_ratio_nudge_threshold: 0.8,
  video_skip_ratio_threshold: 0.3,
  panic_debug_gap_seconds: 10,
  panic_debug_min_bursts: 3,
  concern_backtrack_rate_threshold: 0.4,
  concern_hesitation_rate_threshold: 0.4,
  concern_dwell_ratio_threshold: 0.5,
  slow_dwell_ratio_threshold: 2.0,
  student_radar_slacking_threshold: 2,
  student_radar_struggling_threshold: 2,
  student_radar_integrity_threshold: 1,
  student_radar_default_window_days: 7,
  dashboard_cache_ttl_ms: 60_000,
  # Judging a student against their own cohort (Group Radar). A group
  # baseline is only trusted once `min_group_for_baseline` students have
  # data for the block; below that, only absolute rules apply.
  min_group_for_baseline: 5,
  group_fast_dwell_ratio: 0.4,
  group_slow_dwell_ratio: 2.5,
  hesitation_min_changes: 2,
  hesitation_absolute_changes: 3,
  hesitation_group_percentile: 0.8,
  low_score_threshold: 50,
  low_score_group_gap: 30,
  many_attempts_min: 3,
  many_attempts_group_factor: 2,
  # "Not mastering": at least this many tasks below the pass mark (and below
  # the group) in the window - one bad task in a hundred is not a pattern.
  not_mastering_min_low_scores: 2,
  behind_progress_gap: 20,
  missed_block_group_share: 0.6,
  # Behind: missed at least this many blocks the group has done, and at
  # least this share of them.
  missed_blocks_for_behind: 5,
  missed_blocks_share: 0.1,
  # Rushing / getting stuck count as a pattern only when they show up on at
  # least `pattern_min_blocks` blocks and `pattern_block_share` of the blocks
  # the student visited, and at least `pattern_group_factor` times the
  # group's median share.
  pattern_min_blocks: 3,
  pattern_block_share: 0.25,
  pattern_group_factor: 2,
  # "Pasted code without running it" only counts for a mostly pasted answer.
  no_debug_paste_ratio: 0.5,
  # Course Map: when a block is a problem spot for the whole cohort.
  map_min_students: 3,
  map_low_pass_share: 0.6,
  map_critical_pass_share: 0.4,
  map_attempts_avg: 2.5,
  map_behaviour_share: 0.4,
  exam_focus_loss_threshold: 3,
  exam_paste_ratio_threshold: 0.6,
  exam_risk_yellow_points: 2,
  exam_risk_red_points: 4,
  # A red review priority needs independently confirmed parallel sessions.
  # Technical gaps and ordinary input actions are context, never scored.
  exam_require_server_corroboration_for_red: true,
  exam_concurrent_session_grace_seconds: 10,
  # How a rate is judged against the others sitting the same exam: from
  # `min_baseline_peers` others on, it counts when it clears
  # max(floor, ratio * median, median + spread_k * spread); below
  # `trusted_group_peers` others that bar is also never lower than
  # `small_group_fallback_share` of the absolute limit, and a value of
  # `extreme_factor` times the absolute limit counts whatever the group does.
  exam_min_baseline_peers: 2,
  exam_trusted_group_peers: 8,
  exam_baseline_ratio: 3,
  exam_baseline_spread: 3,
  exam_small_group_fallback_share: 0.5,
  exam_extreme_factor: 2,
  exam_min_minutes_for_rates: 3,
  exam_large_paste_chars: 150,
  # A paste only counts as suspicious (large_paste / paste_ratio) within
  # this many seconds of last returning from being away from the page -
  # otherwise it's far more likely the student moving their own answer
  # between questions than anything fetched from outside the exam.
  exam_paste_away_window_seconds: 60,
  exam_away_incident_min_seconds: 10,
  exam_away_red_incidents: 3,
  exam_away_red_seconds: 60,
  exam_heartbeat_silence_yellow_threshold_seconds: 45,
  exam_heartbeat_silence_red_threshold_seconds: 120,
  exam_machine_typing_min_keys: 50,
  exam_machine_typing_max_dwell_ms: 5,
  exam_clean_typing_min_chars: 500,
  exam_clean_typing_max_correction_ratio: 0.01,
  proctoring_monitor_idle_timeout_minutes: 180

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
