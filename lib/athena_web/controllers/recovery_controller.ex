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

  def redeem(
        %{assigns: %{current_user: nil}} = conn,
        %{"recovery" => %{"login" => login, "recovery_code" => code}}
      )
      when is_binary(login) and is_binary(code) do
    case Identity.redeem_recovery_code(login, code, LoginClientIP.resolve(conn)) do
      {:ok, token} ->
        conn
        |> configure_session(renew: true)
        |> put_session(:password_reset_token, token)
        |> redirect(to: ~p"/auth/recovery/password")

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
