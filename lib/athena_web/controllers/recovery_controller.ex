defmodule AthenaWeb.RecoveryController do
  use AthenaWeb, :controller

  alias Athena.Identity
  alias AthenaWeb.LoginClientIP

  plug :prevent_caching

  def new(%{assigns: %{current_user: nil}} = conn, _params) do
    render(conn, :new, form: Phoenix.Component.to_form(%{}, as: :recovery))
  end

  def new(conn, _params), do: redirect(conn, to: ~p"/me")

  def issue(
        %{assigns: %{current_user: %{status: :active} = account}} = conn,
        %{"recovery" => %{"current_password" => password}}
      )
      when is_binary(password) do
    case Identity.issue_recovery_codes(account, password, LoginClientIP.resolve(conn)) do
      {:ok, codes} ->
        render(conn, :codes, codes: codes)

      {:error, {:rate_limited, seconds}} ->
        retry(conn, ~p"/me", seconds)

      {:error, :invalid_credentials} ->
        conn
        |> put_flash(:error, gettext("Could not generate recovery codes. Check your password."))
        |> redirect(to: ~p"/me")
    end
  end

  def issue(conn, _params), do: redirect(conn, to: ~p"/auth/login")

  def issue_admin(
        %{assigns: %{current_user: account}} = conn,
        %{
          "id" => id,
          "admin_recovery" => %{"confirmed" => "yes", "operation" => operation} = params
        }
      )
      when not is_nil(account) do
    case Identity.issue_admin_recovery_code(account, id, admin_operation(operation, params)) do
      {:ok, :requested} ->
        redirect(conn, to: ~p"/admin/users/#{id}/recovery-code")

      {:ok, {:issued, code, login}} ->
        render(conn, :admin_code, code: code, login: login)

      {:ok, {:approved, code, login, _requester}} ->
        render(conn, :admin_code, code: code, login: login)

      {:error, :stale_request} ->
        conn
        |> put_flash(:error, gettext("The recovery request changed or expired. Review it again."))
        |> redirect(to: ~p"/admin/users/#{id}/recovery-code")

      {:error, :forbidden} ->
        conn
        |> put_flash(:error, gettext("You cannot issue a recovery code for this account."))
        |> redirect(to: ~p"/admin/users")
    end
  end

  def issue_admin(%{assigns: %{current_user: nil}} = conn, _params),
    do: redirect(conn, to: ~p"/auth/login")

  def issue_admin(conn, %{"id" => id}) do
    conn
    |> put_flash(:error, gettext("Confirm the user's identity before proceeding."))
    |> redirect(to: ~p"/admin/users/#{id}/recovery-code")
  end

  def redeem(
        %{assigns: %{current_user: nil}} = conn,
        %{"recovery" => %{"login" => login, "recovery_code" => code} = params}
      )
      when is_binary(login) and is_binary(code) do
    with {:ok, method} <- recovery_method(Map.get(params, "method", "personal")),
         {:ok, token} <-
           Identity.redeem_recovery_code(login, code, LoginClientIP.resolve(conn), method) do
      conn
      |> configure_session(renew: true)
      |> put_session(:password_reset_token, token)
      |> redirect(to: ~p"/auth/recovery/password")
    else
      {:error, {:rate_limited, seconds}} ->
        retry(conn, ~p"/auth/recovery", seconds)

      {:error, :invalid_credentials} ->
        recovery_error(conn)
    end
  end

  def redeem(%{assigns: %{current_user: nil}} = conn, _params), do: recovery_error(conn)
  def redeem(conn, _params), do: redirect(conn, to: ~p"/me")

  def edit(%{assigns: %{current_user: nil}} = conn, _params) do
    if get_session(conn, :password_reset_token) do
      render(conn, :edit, form: Phoenix.Component.to_form(%{}, as: :recovery))
    else
      recovery_error(conn)
    end
  end

  def edit(conn, _params), do: redirect(conn, to: ~p"/me")

  def update(
        %{assigns: %{current_user: nil}} = conn,
        %{"recovery" => %{"password" => password, "password_confirmation" => confirmation}}
      )
      when is_binary(password) and is_binary(confirmation) do
    with token when is_binary(token) <- get_session(conn, :password_reset_token),
         :ok <- validate_password(password, confirmation),
         {:ok, _account} <- Identity.recover_password(token, password) do
      conn
      |> delete_session(:password_reset_token)
      |> configure_session(renew: true)
      |> put_flash(:info, gettext("Password updated. Sign in with your new password."))
      |> redirect(to: ~p"/auth/login")
    else
      {:error, :password_mismatch} ->
        password_error(conn, gettext("Passwords do not match."))

      {:error, :invalid_password} ->
        password_error(conn, gettext("The new password does not meet the requirements."))

      {:error, %Ecto.Changeset{}} ->
        password_error(conn, gettext("The new password does not meet the requirements."))

      _ ->
        conn |> delete_session(:password_reset_token) |> recovery_error()
    end
  end

  def update(%{assigns: %{current_user: nil}} = conn, _params), do: recovery_error(conn)
  def update(conn, _params), do: redirect(conn, to: ~p"/me")

  defp admin_operation("issue", _params), do: :issue
  defp admin_operation("request", _params), do: :request
  defp admin_operation("approve", %{"request_id" => id}), do: {:approve, id}
  defp admin_operation(_operation, _params), do: :invalid

  defp recovery_method("personal"), do: {:ok, :personal}
  defp recovery_method("admin"), do: {:ok, :admin}
  defp recovery_method(_method), do: {:error, :invalid_credentials}

  defp validate_password(password, confirmation) do
    cond do
      password != confirmation -> {:error, :password_mismatch}
      not Regex.match?(Identity.password_regex(), password) -> {:error, :invalid_password}
      true -> :ok
    end
  end

  defp password_error(conn, message) do
    conn |> put_flash(:error, message) |> redirect(to: ~p"/auth/recovery/password")
  end

  defp recovery_error(conn) do
    conn
    |> put_flash(:error, gettext("The recovery code or password reset session is invalid."))
    |> redirect(to: ~p"/auth/recovery")
  end

  defp retry(conn, path, seconds) do
    conn
    |> put_resp_header("retry-after", Integer.to_string(seconds))
    |> put_flash(
      :error,
      gettext("Too many login attempts. Try again in %{seconds} s.", seconds: seconds)
    )
    |> redirect(to: path)
  end

  defp prevent_caching(conn, _opts), do: put_resp_header(conn, "cache-control", "no-store")
end
