require 'spec_helper'

describe "sns/login/oid", type: :feature, dbscope: :example, js: true, keycloak: true do
  let(:name) { unique_id }
  let(:filename) { unique_id }
  let(:client_id) { unique_id }
  let(:client_secret) { unique_id }
  # シラサギへアクセスする URL のオリジン。Keycloak に登録するコールバックの URL に含まれる
  let(:host) { "http://127.0.0.1:#{Capybara.current_session.server.port}" }
  let(:keycloak_usernames) { [sys_user.email] }
  let(:realm) do
    create_keycloak_oidc_realm(
      usernames: keycloak_usernames, client_id: client_id, client_secret: client_secret,
      redirect_uris: keycloak_oidc_redirect_uris(filename, host: host))
  end
  let(:response_mode) { nil }
  let(:claims) { nil }

  before do
    create_keycloak_oidc_auth(
      realm: realm, name: name, filename: filename, client_id: client_id, client_secret: client_secret,
      response_type: response_type, response_mode: response_mode)
    Sys::Auth::OpenIdConnect.find_by(filename: filename).update!(claims: claims) if claims

    @save_app_host = Capybara.app_host
    Capybara.app_host = host
  end

  after do
    Capybara.app_host = @save_app_host
  end

  shared_examples "oid login is" do
    it do
      visit sns_mypage_path
      click_on name

      # below form is outside of SHIRASAGI. it's Keycloak
      keycloak_login(sys_user.email)

      #
      # Now back to SHIRASAGI
      #
      I18n.with_locale(sys_user.lang.try { |lang| lang.to_sym } || I18n.default_locale) do
        # confirm a user has been logged-in
        expect(page).to have_css("nav.user .user-name", text: sys_user.name)
        expect(page).to have_css(".main-navi", text: I18n.t("sns.account"))
      end

      # SSO トークンは 1 回しか使えない（コールバックで削除される）
      expect(SS::SSOToken.count).to eq 0

      I18n.with_locale(sys_user.lang.try { |lang| lang.to_sym } || I18n.default_locale) do
        # do logout
        within ".user-navigation" do
          wait_for_event_fired("turbo:frame-load") { click_on sys_user.name }
          click_on I18n.t("ss.logout")
        end
      end

      # confirm a login form has been shown
      expect(page).to have_css(".login-box", text: I18n.t("ss.login", locale: I18n.default_locale))
      expect(page).to have_css("li", text: name)
    end
  end

  context "with implicit flow" do
    let(:response_type) { "id_token" }

    # Keycloak は、既定でフラグメント（# 以降）で id_token を返す
    it_behaves_like "oid login is"

    # Keycloak からシラサギへクロスサイトで POST される（SameSite=Lax のセッションの Cookie は付かない）
    context "when response_mode is form_post" do
      let(:response_mode) { "form_post" }

      it_behaves_like "oid login is"
    end
  end

  context "with authorization code flow" do
    let(:response_type) { "code" }

    it_behaves_like "oid login is"

    context "when response_mode is form_post" do
      let(:response_mode) { "form_post" }

      it_behaves_like "oid login is"
    end
  end

  context "when user is identified by preferred_username" do
    let(:user) { create :ss_user, uid: unique_id }
    let(:response_type) { "code" }
    let(:keycloak_usernames) { [user.uid] }
    let(:claims) { %w(preferred_username) }

    it do
      visit sns_mypage_path
      click_on name

      # below form is outside of SHIRASAGI. it's Keycloak
      keycloak_login(user.uid)

      #
      # Now back to SHIRASAGI
      #
      I18n.with_locale(user.lang.try { |lang| lang.to_sym } || I18n.default_locale) do
        # confirm a user has been logged-in
        expect(page).to have_css("nav.user .user-name", text: user.name)
      end
    end
  end

  context "when unregistered user is responded (this means authentication was succeeded but authorization was failed)" do
    let(:response_type) { "code" }
    let(:unregistered_username) { "#{unique_id}@example.jp" }
    let(:keycloak_usernames) { [unregistered_username] }

    it do
      visit sns_mypage_path
      click_on name

      # below form is outside of SHIRASAGI. it's Keycloak
      keycloak_login(unregistered_username)

      #
      # Now back to SHIRASAGI
      #

      # confirm a error message is shown
      expect(page).to have_css(".error-message", text: I18n.t("sns.errors.invalid_login", locale: I18n.default_locale))
      expect(page).to have_no_css("nav.user")
    end
  end

  context "when user directly log in to gws with implicit flow" do
    let(:response_type) { "id_token" }

    it do
      # ensure that sys_user is created before gws_site is created
      sys_user
      visit gws_portal_path(site: gws_site)
      expect(page).to have_css("#page-login")
      click_on name

      # below form is outside of SHIRASAGI. it's Keycloak
      keycloak_login(sys_user.email)

      #
      # Now back to SHIRASAGI
      #
      I18n.with_locale(sys_user.lang.try { |lang| lang.to_sym } || I18n.default_locale) do
        # confirm a user has been logged-in
        expect(page).to have_css("nav.user .user-name", text: sys_user.name)
        # confirm gws_portal is shown to user
        expect(page).to have_css("#head .application-menu .gws .current", text: I18n.t('ss.links.gws'))
      end
    end
  end
end
