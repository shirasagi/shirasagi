require 'spec_helper'

# インプリシットフローで、IdP がフラグメント（# 以降）で返した値をコールバックへ POST し直すページを確認する。
#
# このページは、パラメータのない GET でコールバックを開くと表示され、フラグメントの値をフォームに設定して送信する。
# フラグメントは誰でも自由に組み立てられる（このページへのリンクを踏ませるだけでよい）ため、
# フラグメントに含めた HTML やスクリプトが実行されないことを確認する。
describe "sns/login/open_id_connect implicit flow post back", type: :feature, dbscope: :example, js: true do
  # 実行されたら sessionStorage に印を付けるスクリプト。
  # sessionStorage は同じオリジンであればページを移動しても残るため、フォームの送信後に確認できる。
  def xss_script(mark)
    %(<script>sessionStorage.setItem("xss", "#{mark}")</script>)
  end

  def fragment_of(pairs)
    pairs.map { |key, value| "#{ERB::Util.url_encode(key)}=#{ERB::Util.url_encode(value)}" }.join("&")
  end

  def callback_path
    sns_login_open_id_connect_callback_path(id: auth.filename)
  end

  context "when the fragment contains html in a key or a value" do
    # IdP を経由せずにコールバックを開くので、IdP はテスト用のモックでよい
    let!(:auth) do
      Sys::Auth::OpenIdConnect.create!(
        name: unique_id, filename: unique_id, text: sys_user.email,
        client_id: unique_id, in_client_secret: unique_id,
        issuer: "http://#{unique_id}.example.jp", response_type: "id_token"
      )
    end

    before do
      server = Capybara.current_session.server
      host = "#{server.host}:#{server.port}"

      auth.auth_url = sns_login_open_id_connect_implicit_url(protocol: "http", host: host, id: auth.filename)
      auth.save!
    end

    it do
      fragment = fragment_of(
        %(x"><img src=x>#{xss_script("key")}) => "1",
        "state" => %("><img src=x>#{xss_script("value")}),
        "id_token" => %("><img src=x>#{xss_script("id_token")}))
      visit "#{callback_path}##{fragment}"

      # フォームが送信され、コールバックの結果（検証に失敗するので 403）のページへ移動するまで待つ
      expect(page).to have_no_css("form.sso")
      expect(page.evaluate_script(%(sessionStorage.getItem("xss")))).to be_nil
      expect(page).to have_no_css("nav.user")
    end
  end

  # Keycloak は、インプリシットフローの既定（response_mode を指定しない場合）でフラグメントで値を返す。
  # このページを経てログインできることを確認する。
  context "when the IdP returns values in the fragment", keycloak: true do
    let(:name) { unique_id }
    let(:filename) { unique_id }
    let(:client_id) { unique_id }
    let(:client_secret) { unique_id }
    # シラサギへアクセスする URL のオリジン。Keycloak に登録するコールバックの URL に含まれる
    let(:host) { "http://127.0.0.1:#{Capybara.current_session.server.port}" }
    let(:realm) do
      create_keycloak_oidc_realm(
        usernames: [sys_user.email], client_id: client_id, client_secret: client_secret,
        redirect_uris: keycloak_oidc_redirect_uris(filename, host: host))
    end

    before do
      create_keycloak_oidc_auth(
        realm: realm, name: name, filename: filename, client_id: client_id, client_secret: client_secret,
        response_type: "id_token")

      @save_app_host = Capybara.app_host
      Capybara.app_host = host
    end

    after do
      Capybara.app_host = @save_app_host
    end

    it do
      visit sns_mypage_path
      click_on name

      # below form is outside of SHIRASAGI. it's Keycloak
      keycloak_login(sys_user.email)

      #
      # Now back to SHIRASAGI
      #
      I18n.with_locale(sys_user.lang.try { |lang| lang.to_sym } || I18n.default_locale) do
        expect(page).to have_css("nav.user .user-name", text: sys_user.name)
      end
      expect(SS::SSOToken.count).to eq 0
    end
  end
end
