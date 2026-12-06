defmodule AthenaWeb.Router do
  use AthenaWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {AthenaWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :put_locale
    plug AthenaWeb.Plugs.PutTimezone
    plug AthenaWeb.Plugs.FetchCurrentUser
    plug AthenaWeb.Plugs.RememberPermalink
    plug AthenaWeb.Plugs.Trace
  end

  pipeline :app_layout do
    plug :put_layout, html: {AthenaWeb.Layouts, :app}
  end

  pipeline :api do
    plug :accepts, ["json"]
    plug AthenaWeb.Plugs.Trace
  end

  scope "/", AthenaWeb do
    pipe_through [:browser, :app_layout]

    get "/", PageController, :home
    get "/community", PageController, :redirect_to_messenger
    get "/locale/:locale", LocaleController, :set
    post "/auth/log_in", SessionController, :create
    delete "/auth/log_out", SessionController, :delete
    get "/auth/recovery", RecoveryController, :new
    post "/auth/recovery", RecoveryController, :redeem
    get "/auth/recovery/password", RecoveryController, :edit
    post "/auth/recovery/password", RecoveryController, :update
    post "/me/recovery-codes", RecoveryController, :issue
    post "/admin/users/:id/recovery-code", RecoveryController, :issue_admin
    post "/auth/passkey/options", PasskeyController, :login_options
    post "/auth/passkey", PasskeyController, :login
    get "/me/passkeys", PasskeyController, :index
    post "/me/passkeys/options", PasskeyController, :registration_options
    post "/me/passkeys", PasskeyController, :register
    post "/me/passkeys/:id/revoke", PasskeyController, :revoke
  end

  scope "/media", AthenaWeb do
    pipe_through :browser

    get "/*path", MediaController, :download
  end

  scope "/teaching", AthenaWeb do
    pipe_through :browser

    get "/cohorts/:id/gradebook/:course_id/export.csv", GradebookExportController, :download
  end

  scope "/studio", AthenaWeb do
    pipe_through :browser

    post "/library/export", LibraryExportController, :download

    get "/surveys/:id/export.csv", SurveyExportController, :download
    get "/surveys/:id/export.long.csv", SurveyExportController, :download_long
  end

  live_session :public,
    session: {AthenaWeb.PasskeyOrigin, :live_session, []},
    layout: {AthenaWeb.Layouts, :app},
    on_mount: [{AthenaWeb.Hooks.Timezone, :default}, {AthenaWeb.Hooks.Auth, :default}] do
    scope "/auth", AthenaWeb do
      pipe_through :browser
      live "/login", AuthLive.Login, :new
    end
  end

  live_session :require_password_change,
    layout: {AthenaWeb.Layouts, :app},
    on_mount: [
      {AthenaWeb.Hooks.Timezone, :default},
      {AthenaWeb.Hooks.Auth, :default},
      {AthenaWeb.Hooks.Auth, :require_authenticated_user}
    ] do
    scope "/", AthenaWeb do
      pipe_through :browser
      live "/force-password-change", AuthLive.ForcePasswordChange
    end
  end

  live_session :authenticated,
    session: {AthenaWeb.PasskeyOrigin, :live_session, []},
    layout: {AthenaWeb.Layouts, :dashboard},
    on_mount: [
      {AthenaWeb.Hooks.Timezone, :default},
      {AthenaWeb.Hooks.Auth, :default},
      {AthenaWeb.Hooks.Auth, :require_authenticated_user},
      {AthenaWeb.Hooks.Auth, :ensure_password_changed},
      {AthenaWeb.Hooks.Messenger, :default}
    ] do
    scope "/", AthenaWeb do
      pipe_through :browser
      live "/dashboard", DashboardLive.Index, :index
      live "/me", AccountLive.Profile, :index
      live "/profile/:id", AccountLive.Profile, :index
      live "/daily-challenge", LearnLive.DailyChallenge, :index

      live "/go/blocks/:id/edit", PermalinkLive, :edit_block
      live "/go/sections/:id/edit", PermalinkLive, :edit_section
      live "/go/blocks/:id", PermalinkLive, :block
      live "/go/sections/:id", PermalinkLive, :section

      live "/files", FileLive.Index, :index
      live "/announcements", AnnouncementLive.Index, :index

      live "/messenger", MessengerLive.Index, :index
      live "/messenger/new", MessengerLive.Index, :new
      live "/messenger/:conversation_id", MessengerLive.Index, :show

      live "/docs", DocsLive, :index
      live "/docs/*path", DocsLive, :show

      scope "/learn", LearnLive do
        live "/", Index, :index
        live "/courses/:id", Course, :index
        live "/courses/:id/play", Player, :play
        live "/courses/:id/play/:section_id", Player, :play
        live "/courses/:id/exam/:block_id", Exam
        live "/courses/:id/ticket/:block_id", TicketExam
        live "/courses/:id/leaderboard", Leaderboard, :index
      end

      scope "/studio", StudioLive do
        live "/courses", Courses, :index
        live "/courses/new", Courses, :new
        live "/courses/:id/edit", Courses, :edit

        live "/library", Library, :index
        live "/library/new", Library, :new
        live "/library/:id/edit", Library, :edit
        live "/library/:id/editor", LibraryEditor, :index

        live "/surveys", Surveys, :index
        live "/surveys/new", Surveys, :new
        live "/surveys/:id/edit", Surveys, :edit
        live "/surveys/:id/builder", SurveyBuilder, :index
        live "/surveys/:id/results", SurveyResults, :index

        live "/characters", Characters, :index
        live "/characters/new", Characters, :new
        live "/characters/:id/edit", Characters, :edit

        live "/courses/:id/library", Library, :course_library
        live "/courses/:id/library/new", Library, :new
        live "/courses/:id/library/:block_id/edit", Library, :edit
        live "/courses/:id/library/:block_id/editor", LibraryEditor, :course_library

        live "/courses/:id/builder", Builder, :index
        live "/courses/:id/builder/sections/:section_id", Builder, :section

        live "/courses/:id/builder/sections/:section_id/blocks/:block_id",
             Builder,
             :block

        live "/competitions", Competitions, :index
        live "/competitions/new", Competitions, :new
        live "/competitions/:id/edit", Competitions, :edit

        live "/competitions/:id/builder", Builder, :index
        live "/competitions/:id/builder/sections/:section_id", Builder, :section

        live "/competitions/:id/builder/sections/:section_id/blocks/:block_id",
             Builder,
             :block
      end

      scope "/teaching", TeachingLive do
        live "/cohorts", Cohorts, :index
        live "/cohorts/new", Cohorts, :new
        live "/cohorts/:id", CohortDetails, :index
        live "/cohorts/:id/settings/chat", CohortDetails, :chat_settings
        live "/cohorts/:id/add_student", CohortDetails, :add_student
        live "/cohorts/:id/enroll_course", CohortDetails, :enroll_course
        live "/cohorts/:id/edit", Cohorts, :edit
        live "/cohorts/:id/access/:course_id", CohortAccess, :index
        live "/cohorts/:id/engagement/:course_id", CohortEngagement, :index
        live "/cohorts/:id/gradebook/:course_id", CohortGradebook, :index
        live "/courses/:course_id/engagement/compare", CourseEngagementCompare, :index

        live "/teams", Teams, :index
        live "/teams/new", Teams, :new
        live "/teams/:id", CohortDetails, :index
        live "/teams/:id/settings/chat", CohortDetails, :chat_settings
        live "/teams/:id/add_student", CohortDetails, :add_student
        live "/teams/:id/enroll_course", CohortDetails, :enroll_course
        live "/teams/:id/edit", Teams, :edit
        live "/teams/:id/access/:course_id", CohortAccess, :index
        live "/teams/:id/engagement/:course_id", CohortEngagement, :index
        live "/teams/:id/gradebook/:course_id", CohortGradebook, :index

        live "/instructors", Instructors, :index
        live "/instructors/new", Instructors, :new
        live "/instructors/:id/edit", Instructors, :edit

        live "/grading", Grading, :index
        live "/grading/:id", GradingDetail
        live "/grading/:id/monitor", GradingMonitor

        live "/sprints", Sprints, :index
      end

      scope "/admin", AdminLive do
        live "/users", Users, :index
        live "/users/new", Users, :new
        live "/users/:id/edit", Users, :edit
        live "/users/:id/recovery-code", Users, :recovery
        live "/roles", Roles, :index
        live "/roles/new", Roles, :new
        live "/roles/:id/edit", Roles, :edit
        live "/files", Files, :index
        live "/announcements", Announcements, :index
        live "/announcements/new", AnnouncementForm, :new
        live "/announcements/:id/edit", AnnouncementForm, :edit
        live "/announcements/:id", AnnouncementShow, :show
        live "/settings", Settings, :index

        live "/gamification", Gamification, :index
        live "/gamification/new", Gamification, :new
        live "/gamification/:id/edit", Gamification, :edit
      end
    end
  end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:athena, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: AthenaWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  defp put_locale(conn, _opts) do
    locale = get_session(conn, :locale) || Athena.SystemSettings.default_locale()

    Gettext.put_locale(AthenaWeb.Gettext, locale)
    conn
  end
end
