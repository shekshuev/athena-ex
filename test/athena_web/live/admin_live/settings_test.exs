defmodule AthenaWeb.AdminLive.SettingsTest do
  use AthenaWeb.ConnCase, async: true

  import Athena.Factory
  import Phoenix.LiveViewTest

  alias Athena.{Media, SystemSettings}

  test "disabling the messenger hides navigation and redirects existing and new chat visits", %{
    conn: conn
  } do
    admin =
      insert(:account, role: insert(:role, permissions: ["settings.read", "settings.update"]))

    recipient = insert(:account)
    {:ok, conversation} = Athena.Messaging.find_or_create_direct_conversation(admin, recipient.id)

    assert {:ok, message} =
             Athena.Messaging.post_message(admin, conversation, %{"body" => "history"})

    conn = init_test_session(conn, %{account_id: admin.id})
    {:ok, chat, _html} = live(conn, ~p"/messenger/#{conversation.id}")
    {:ok, settings, _html} = live(conn, ~p"/admin/settings")
    {:ok, dashboard, _html} = live(conn, ~p"/dashboard")

    assert has_element?(dashboard, "#sidebar-messenger")

    settings
    |> form("#direct-message-mode-form", setting: %{direct_message_mode: "disabled"})
    |> render_submit()

    assert Athena.SystemSettings.direct_message_mode() == :disabled
    assert [] == Athena.Messaging.search_direct_message_contacts(admin, recipient.login)

    assert {:error, :direct_messages_restricted} =
             Athena.Messaging.find_or_create_direct_conversation(admin, recipient.id)

    assert {:error, :direct_messages_restricted} =
             Athena.Messaging.edit_message(admin, message, %{"body" => "blocked"})

    assert_redirect(chat, ~p"/dashboard")
    refute has_element?(dashboard, "#sidebar-messenger")
    refute has_element?(settings, "#sidebar-messenger")

    assert {:error, :direct_messages_restricted} =
             Athena.Messaging.post_message(admin, conversation, %{"body" => "blocked"})

    cohort = insert(:cohort)
    Athena.Messaging.add_cohort_participant(cohort.id, admin.id)
    {:ok, group} = Athena.Messaging.ensure_cohort_conversation(cohort)

    assert {:error, :direct_messages_restricted} =
             Athena.Messaging.post_message(admin, group, %{"body" => "group message"})

    for path <- [
          ~p"/messenger",
          ~p"/messenger/new",
          ~p"/messenger/#{conversation.id}",
          ~p"/messenger/#{group.id}"
        ] do
      assert {:error, {:redirect, %{to: "/dashboard"}}} = live(conn, path)
    end

    assert {:ok, %{body: "history"}} = Athena.Messaging.get_message(message.id)

    settings
    |> form("#direct-message-mode-form", setting: %{direct_message_mode: "open"})
    |> render_submit()

    assert has_element?(dashboard, "#sidebar-messenger")
    assert {:ok, reopened, _html} = live(conn, ~p"/messenger/#{conversation.id}")
    assert has_element?(reopened, "#composer-#{conversation.id}")
    assert has_element?(reopened, "#msg-view-#{message.id}", "history")
  end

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
    assert has_element?(view, "#direct-message-mode-form select[disabled]")

    assert {:error, :forbidden} =
             SystemSettings.update(user, :direct_message_mode, %{direct_message_mode: :disabled})

    assert {:error, :forbidden} =
             SystemSettings.update(user, :default_locale, %{default_locale: "ru"})
  end

  test "direct navigation requires settings read permission", %{conn: conn} do
    user = insert(:account, role: insert(:role, permissions: []))

    assert {:error, {:redirect, %{to: "/"}}} =
             live(init_test_session(conn, %{account_id: user.id}), ~p"/admin/settings")
  end
end
