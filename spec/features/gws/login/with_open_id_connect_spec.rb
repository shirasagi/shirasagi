require 'spec_helper'

describe "gws_login", type: :feature, dbscope: :example, js: true, keycloak: true do
  let!(:site) { gws_site }
  let!(:user) { gws_user }
  let(:name) { unique_id }
  let(:filename) { unique_id }
  let(:client_id) { unique_id }
  let(:client_secret) { unique_id }
  # シラサギへアクセスする URL のオリジン。Keycloak に登録するコールバックの URL に含まれる
  let(:host) { "http://127.0.0.1:#{Capybara.current_session.server.port}" }
  let(:realm) do
    create_keycloak_oidc_realm(
      usernames: [user.email], client_id: client_id, client_secret: client_secret,
      redirect_uris: keycloak_oidc_redirect_uris(filename, host: host))
  end

  before do
    create_keycloak_oidc_auth(
      realm: realm, name: name, filename: filename, client_id: client_id, client_secret: client_secret,
      response_type: response_type)

    presence = user.user_presence(site)
    presence.sync_available_state = "enabled"
    presence.sync_unavailable_state = "enabled"
    presence.save!

    @save_app_host = Capybara.app_host
    Capybara.app_host = host
  end

  after do
    Capybara.app_host = @save_app_host
  end

  shared_examples "open id connect login is" do
    it do
      visit gws_login_path(site: site)
      click_on name

      # below form is outside of SHIRASAGI. it's Keycloak
      keycloak_login(user.email)

      #
      # Now back to SHIRASAGI
      #

      # confirm a user has been logged-in
      expect(page).to have_css("nav.user .user-name", text: user.name)
      # confirm gws_portal is shown to user
      expect(page).to have_css("#head .application-menu .gws .current", text: I18n.t('ss.links.gws', locale: user.lang))

      presence = Gws::User.find(user.id).user_presence(site)
      expect(presence.state).to eq "available"

      # do logout
      within ".user-navigation" do
        wait_for_event_fired("turbo:frame-load") { click_on user.name }
        click_on I18n.t("ss.logout", locale: user.lang)
      end

      # confirm a login form has been shown
      expect(page).to have_css(".login-box", text: I18n.t("ss.login", locale: I18n.default_locale))
      expect(page).to have_css("li", text: name)
      # and confirm browser back to gws_login
      expect(current_path).to eq gws_login_path(site: site)

      presence.reload
      expect(presence.state).to eq "unavailable"
    end
  end

  context "with open id connect (implicit flow)" do
    let(:response_type) { "id_token" }

    it_behaves_like "open id connect login is"
  end

  context "with open id connect (authorization code flow)" do
    let(:response_type) { "code" }

    it_behaves_like "open id connect login is"
  end
end
