defmodule AthenaWeb.Hooks.Auth do
  @moduledoc """
  LiveView hooks for authentication and authorization.

  Provides hooks to mount the current user from the session (`:default`)
  and to restrict access to authenticated users only (`:require_authenticated_user`).
  """
  import Phoenix.LiveView
  import Phoenix.Component
  alias Athena.{Identity, Repo}
  alias Athena.Identity.Account
  alias Athena.Learning.TestRunSession

  @doc """
  Main entry point for authentication hooks.

  Supports:
  - `:default` - Mounts the current user from session.
  - `:require_authenticated_user` - Redirects to login if user is missing.
  - `:test_run` - Mounts the ephemeral test-run account instead of the real
    session user, for `AthenaWeb.LearnLive.Player` when nested inside the
    course builder's "test run" modal (see `Athena.Learning.TestRuns`). A
    no-op for every other mount, since it only acts when
    `session["test_run_id"]` is present – which never happens for a real
    student's own `session`, only for the signed session LiveView's own
    `live_render/3` mints server-side.
  """
  @spec on_mount(atom(), map(), map(), Phoenix.LiveView.Socket.t()) ::
          {:cont, Phoenix.LiveView.Socket.t()} | {:halt, Phoenix.LiveView.Socket.t()}
  def on_mount(:default, _params, session, socket) do
    locale = session["locale"] || Athena.SystemSettings.default_locale()
    Gettext.put_locale(AthenaWeb.Gettext, locale)

    case session["account_id"] do
      nil ->
        {:cont, assign(socket, :current_user, nil)}

      account_id ->
        if connected?(socket) do
          Phoenix.PubSub.subscribe(Athena.PubSub, "account_updates:#{account_id}")
        end

        version = session["account_session_version"] || 0

        case Identity.get_session_account(account_id, version, preload: [:role, :profile]) do
          {:ok, %{status: :active} = account} ->
            maybe_connect_auth_events(socket, account)

            socket =
              socket
              |> assign(:current_user, account)
              |> attach_hook(:current_user_reloader, :handle_info, &reload_user_on_event/2)

            {:cont, socket}

          _ ->
            {:cont, assign(socket, :current_user, nil)}
        end
    end
  end

  def on_mount(:require_authenticated_user, _params, _session, socket) do
    if socket.assigns[:current_user] do
      {:cont, socket}
    else
      {:halt, redirect(socket, to: "/auth/login")}
    end
  end

  def on_mount(:test_run, _params, %{"test_run_id" => session_id}, socket) do
    with %TestRunSession{status: :active} = test_run_session <-
           Repo.get(TestRunSession, session_id),
         :gt <- DateTime.compare(test_run_session.expires_at, DateTime.utc_now()),
         %{status: :active} = account <- Repo.get(Account, test_run_session.ephemeral_account_id) do
      {:cont,
       assign(socket,
         current_user: account,
         test_run: true,
         test_run_course_id: test_run_session.course_id,
         test_run_section_id: test_run_session.section_id
       )}
    else
      _ -> {:cont, socket}
    end
  end

  def on_mount(:test_run, _params, _session, socket), do: {:cont, socket}

  def on_mount(:ensure_password_changed, _params, _session, socket) do
    if socket.assigns.current_user && socket.assigns.current_user.must_change_password do
      {:halt, Phoenix.LiveView.redirect(socket, to: "/force-password-change")}
    else
      {:cont, socket}
    end
  end

  defp maybe_connect_auth_events(socket, account) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(Athena.PubSub, "role_updates:#{account.role_id}")
    end
  end

  defp reload_user_on_event(event, socket)
       when event in [:role_updated, :account_updated, :sessions_revoked] do
    %{id: account_id, session_version: version} = socket.assigns.current_user

    case Identity.get_session_account(account_id, version, preload: [:role, :profile]) do
      {:ok, %{status: :active} = fresh_account} ->
        socket = assign(socket, :current_user, fresh_account)

        required_perm = socket.assigns[:required_permission]

        if required_perm && not Identity.can?(fresh_account, required_perm) do
          {:halt,
           socket
           |> put_flash(
             :error,
             Gettext.dgettext(
               AthenaWeb.Gettext,
               "errors",
               "You don't have permission to access this page."
             )
           )
           |> redirect(to: "/dashboard")}
        else
          {:halt, socket}
        end

      {:ok, _} ->
        {:halt, push_event(socket, "force_logout", %{})}

      {:error, :not_found} ->
        {:halt, redirect(socket, to: "/auth/login")}
    end
  end

  defp reload_user_on_event(_message, socket), do: {:cont, socket}
end
