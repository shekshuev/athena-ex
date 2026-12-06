defmodule Athena.MixProject do
  use Mix.Project

  def project do
    [
      app: :athena,
      version: "0.16.0",
      elixir: "~> 1.15",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: compilers(Mix.env()),
      listeners: [Phoenix.CodeReloader],
      releases: releases(),
      dialyzer: [
        flags: [:no_opaque],
        plt_add_apps: [:ex_unit, :mix]
      ]
    ]
  end

  # Each release is a self-contained deployment artifact. The release name is
  # exposed to the running node via the RELEASE_NAME env var (set by the
  # generated bin/<name> script), which config/runtime.exs reads to determine
  # the node's role and, for runner releases, its language family – this is
  # the only place that distinction is made; there is no operator-facing role
  # env var.
  defp releases do
    [
      web: [applications: [athena: :permanent]],
      runner_db: [applications: [athena: :permanent]],
      runner_compiled: [applications: [athena: :permanent]],
      runner_script: [applications: [athena: :permanent]],
      runner_jvm: [applications: [athena: :permanent]],
      runner_dotnet: [applications: [athena: :permanent]]
    ]
  end

  defp compilers(:test), do: [:phoenix_live_view] ++ Mix.compilers()
  defp compilers(_), do: [:boundary, :phoenix_live_view] ++ Mix.compilers()

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Athena.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test, check: :test]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:phoenix, "~> 1.8.5"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:postgrex, ">= 0.0.0"},
      {:myxql, "~> 0.8.0"},
      {:ch, "~> 0.8.0"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.1.0"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:phoenix_live_dashboard, "~> 0.8.3"},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.3", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      {:swoosh, "~> 1.16"},
      {:req, "~> 0.5"},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:gettext, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:dns_cluster, "~> 0.2.0"},
      {:bandit, "~> 1.5"},
      {:boundary, "~> 0.10", runtime: false},
      {:oban, "~> 2.20"},
      {:tz, "~> 0.28"},
      {:argon2_elixir, "~> 4.0"},
      {:wax_, "~> 0.7.0"},
      {:flop, "~> 0.25.0"},
      {:ex_machina, "~> 2.7.0", only: :test},
      {:cachex, "~> 4.1"},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:ex_aws, "~> 2.5"},
      {:ex_aws_s3, "~> 2.5"},
      {:hackney, "~> 1.18"},
      {:sweet_xml, "~> 0.7"},
      {:ecto_ltree, "~> 0.3.0"},
      {:libcluster, "~> 3.5.0"},
      # Built-in documentation: markdown in priv/docs compiled to HTML.
      {:nimble_publisher, "~> 1.1"},
      {:mdex, "~> 0.9"}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "athena.storage.setup", "assets.setup", "assets.build"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      "assets.setup": [
        "tailwind.install --if-missing",
        "esbuild.install --if-missing",
        "cmd --cd assets npm install"
      ],
      "assets.build": ["compile", "esbuild athena", "cmd --cd assets npm run build:css"],
      "assets.deploy": [
        "cmd --cd assets npm run build:css:minify",
        "esbuild athena --minify",
        "phx.digest"
      ],
      precommit: [
        "compile --warnings-as-errors",
        "deps.unlock --unused",
        "format",
        "credo",
        "test"
      ],
      check: [
        "format",
        "credo",
        "dialyzer",
        "test --exclude isolate",
        "compile --warnings-as-errors"
      ]
    ]
  end
end
