defmodule AthenaWeb.AdminLive.SettingsTest do
  use AthenaWeb.ConnCase, async: true

  import Athena.Factory
  import Phoenix.LiveViewTest

  alias Athena.{Media, SystemSettings}

  test "saves both settings independently and preserves explicit role quotas", %{conn: conn} do
    role = insert(:role, permissions: ["settings.read", "settings.update", "files.read"])
    user = insert(:account, role: role)

    {:ok, view, _html} =
      live(init_test_session(conn, %{account_id: user.id}), ~p"/admin/settings")

    view
    |> form("#default-locale-form", setting: %{default_locale: "ru"})
    |> render_submit()

    view
    |> form("#default-file-quota-form", setting: %{default_file_quota_mib: 250})
    |> render_submit()

    assert SystemSettings.default_locale() == "ru"
    assert Media.get_usage(user.id, role.id).limit == 250 * 1024 * 1024

    assert %{limit: 262_144_000} =
             Enum.find(Media.list_role_quotas(user), &(&1.role.id == role.id))

    assert {:ok, _quota} = Media.set_quota(role.id, 500 * 1024 * 1024)
    assert Media.get_usage(user.id, role.id).limit == 500 * 1024 * 1024
  end

  test "rejects invalid updates without changing the defaults" do
    user =
      insert(:account, role: insert(:role, permissions: ["settings.read", "settings.update"]))

    locale = SystemSettings.default_locale()

    assert {:error, %Ecto.Changeset{}} =
             SystemSettings.update(user, :default_locale, %{default_locale: "invalid"})

    assert {:error, %Ecto.Changeset{}} =
             SystemSettings.update(user, :default_file_quota_mib, %{default_file_quota_mib: -1})

    assert SystemSettings.default_locale() == locale
    assert SystemSettings.default_file_quota_bytes() == 100 * 1024 * 1024
  end

  test "read access allows viewing settings but denies writes", %{conn: conn} do
    user = insert(:account, role: insert(:role, permissions: ["settings.read"]))

    {:ok, view, _html} =
      live(init_test_session(conn, %{account_id: user.id}), ~p"/admin/settings")

    assert has_element?(view, "#default-locale-form select[disabled]")

    assert {:error, :forbidden} =
             SystemSettings.update(user, :default_locale, %{default_locale: "ru"})
  end

  test "direct navigation requires settings read permission", %{conn: conn} do
    user = insert(:account, role: insert(:role, permissions: []))

    assert {:error, {:redirect, %{to: "/"}}} =
             live(init_test_session(conn, %{account_id: user.id}), ~p"/admin/settings")
  end
end
