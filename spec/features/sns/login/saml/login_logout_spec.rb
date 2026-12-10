require 'spec_helper'

describe "sns/login/saml", type: :feature, dbscope: :example, js: true, keycloak: true do
  let(:name) { unique_id }
  let(:filename) { unique_id }
  # シラサギへアクセスする URL のオリジン。SP の entity ID（Keycloak のクライアント ID）に含まれる
  let(:host) { "http://127.0.0.1:#{Capybara.current_session.server.port}" }
  let(:keycloak_usernames) { [] }
  let(:keycloak_issuers) { keycloak_sp_issuers(filename, host: host) }
  let(:sign_assertions) { true }
  let(:want_assertions_signed_state) { "enabled" }
  let(:realm) do
    create_keycloak_realm(usernames: keycloak_usernames, issuers: keycloak_issuers, sign_assertions: sign_assertions)
  end

  before do
    create_keycloak_saml_auth(
      realm: realm, name: name, filename: filename, force_authn_state: "enabled",
      want_assertions_signed_state: want_assertions_signed_state)

    @save_app_host = Capybara.app_host
    Capybara.app_host = host
  end

  after do
    Capybara.app_host = @save_app_host
  end

  shared_examples "saml login is" do
    context "when email is given" do
      it do
        visit sns_mypage_path
        click_on name

        # below form is outside of SHIRASAGI. it's Keycloak
        keycloak_login(user.email)

        #
        # Now back to SHIRASAGI
        #
        I18n.with_locale(user.lang.try { |lang| lang.to_sym } || I18n.default_locale) do
          # confirm a user has been logged-in
          expect(page).to have_css(".main-navi", text: I18n.t("sns.account"))
        end

        if user.type_sso?
          I18n.with_locale(user.lang.try { |lang| lang.to_sym } || I18n.default_locale) do
            # do logout
            within ".user-navigation" do
              wait_for_event_fired("turbo:frame-load") { click_on user.name }

              expect(page).to have_no_link(I18n.t("ss.logout"))
            end
          end
        else
          I18n.with_locale(user.lang.try { |lang| lang.to_sym } || I18n.default_locale) do
            # do logout
            within ".user-navigation" do
              wait_for_event_fired("turbo:frame-load") { click_on user.name }

              click_on I18n.t("ss.logout")
            end
          end

          # confirm a login form has been shown
          expect(page).to have_css(".login-box", text: I18n.t("ss.login", locale: I18n.default_locale))
          expect(page).to have_css("li", text: name)
        end
      end
    end

    context "when uid is given" do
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
          expect(page).to have_css(".main-navi", text: I18n.t("sns.account"))
        end

        if user.type_sso?
          I18n.with_locale(user.lang.try { |lang| lang.to_sym } || I18n.default_locale) do
            # do logout
            within ".user-navigation" do
              wait_for_event_fired("turbo:frame-load") { click_on user.name }
              expect(page).to have_no_link(I18n.t("ss.logout"))
            end
          end
        else
          I18n.with_locale(user.lang.try { |lang| lang.to_sym } || I18n.default_locale) do
            # do logout
            within ".user-navigation" do
              wait_for_event_fired("turbo:frame-load") { click_on user.name }
              click_on I18n.t("ss.logout")
            end
          end

          # confirm a login form has been shown
          expect(page).to have_css(".login-box", text: I18n.t("ss.login", locale: I18n.default_locale))
          expect(page).to have_css("li", text: name)
        end
      end
    end

    # OTP が有効になっている場合、SAML認証には OTP は効果なし
    # 認証基盤側で十分な本人確認がされているという前提で、シラサギ側では追加の本人確認を課さない
    context "when otp is configured" do
      before do
        auth_setting = Sys::Auth::Setting.instance
        auth_setting.mfa_otp_use_state = "always"
        auth_setting.save!
      end

      it do
        visit sns_mypage_path
        click_on name

        # below form is outside of SHIRASAGI. it's Keycloak
        keycloak_login(user.email)

        #
        # Now back to SHIRASAGI
        #
        I18n.with_locale(user.lang.try { |lang| lang.to_sym } || I18n.default_locale) do
          # confirm a user has been logged-in
          expect(page).to have_css(".main-navi", text: I18n.t("sns.account"))
        end

        if user.type_sso?
          I18n.with_locale(user.lang.try { |lang| lang.to_sym } || I18n.default_locale) do
            # do logout
            within ".user-navigation" do
              wait_for_event_fired("turbo:frame-load") { click_on user.name }

              expect(page).to have_no_link(I18n.t("ss.logout"))
            end
          end
        else
          I18n.with_locale(user.lang.try { |lang| lang.to_sym } || I18n.default_locale) do
            # do logout
            within ".user-navigation" do
              wait_for_event_fired("turbo:frame-load") { click_on user.name }

              click_on I18n.t("ss.logout")
            end
          end

          # confirm a login form has been shown
          expect(page).to have_css(".login-box", text: I18n.t("ss.login", locale: I18n.default_locale))
          expect(page).to have_css("li", text: name)
        end
      end
    end
  end

  context "with sns user" do
    let(:user) { create :ss_user, uid: unique_id }
    let(:keycloak_usernames) { [user.email, user.uid] }

    it_behaves_like "saml login is"
  end

  context "with ldap user" do
    let(:user) { create :ss_ldap_user2 }
    let(:keycloak_usernames) { [user.email, user.uid] }

    it_behaves_like "saml login is"
  end

  context "with sso user" do
    let(:user) { create :ss_sso_user }
    let(:keycloak_usernames) { [user.email, user.uid] }

    it_behaves_like "saml login is"
  end

  context "when assertion is not signed (only the response is signed)" do
    let(:keycloak_usernames) { [sys_user.email] }
    let(:sign_assertions) { false }

    context "when assertion signature is required" do
      let(:want_assertions_signed_state) { "enabled" }

      it do
        visit sns_mypage_path
        click_on name

        # below form is outside of SHIRASAGI. it's Keycloak
        keycloak_login(sys_user.email)

        #
        # Now back to SHIRASAGI
        #

        # confirm a error message is shown and the user is not logged in
        expect(page).to have_css(".error-message", text: I18n.t("sns.errors.invalid_login", locale: I18n.default_locale))
        expect(page).to have_no_css(".main-navi", text: I18n.t("sns.account"))
      end
    end

    # 本設定の導入前から使っている IdP（Response 全体にだけ署名する）でも、従来どおりログインできる
    context "when assertion signature is not required" do
      let(:want_assertions_signed_state) { "disabled" }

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
          expect(page).to have_css(".main-navi", text: I18n.t("sns.account"))
        end
      end
    end
  end

  context "when unregistered user is responded (this means authentication was succeeded but authorization was failed)" do
    let(:unregistered_username) { unique_id }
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
    end
  end

  context "when ready state is expired" do
    let(:keycloak_usernames) { [sys_user.email] }

    it do
      visit sns_mypage_path
      click_on name

      # Keycloak のログイン画面が表示された時点で init は完了し、トークンは作成済み
      expect(page).to have_css("form#kc-form-login")
      expect(SS::SSOToken.count).to eq 1
      expired_at = Time.zone.at(SS::SSOToken.first.created.to_i + Sys::Auth::Base::READY_STATE_EXPIRES_IN + 1)

      Timecop.freeze(expired_at) do
        # below form is outside of SHIRASAGI. it's Keycloak
        keycloak_login(sys_user.email)

        #
        # Now back to SHIRASAGI
        #

        # consume が凍結した時刻で処理されるよう、結果の確認まで Timecop のブロック内で待つ
        # confirm 404 error is shown
        expect(page).to have_css("#addon-basic", text: I18n.t("ss.rescues.default.head", locale: I18n.default_locale))
        expect(page).to have_content("404")
      end
    end
  end

  context "when user directly log in to gws" do
    let(:keycloak_usernames) { [sys_user.email] }
    # ensure that sys_user is created before gws_site is created
    let(:keycloak_issuers) { sys_user && keycloak_sp_issuers(filename, host: host) }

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
