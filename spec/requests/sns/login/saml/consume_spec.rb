require 'spec_helper'

# SAML の consume が、SP（シラサギ）の発行した AuthnRequest に対応する応答だけを、1 回だけ受け付けることを確認する。
describe "sns/login/saml#consume", type: :request, dbscope: :example, keycloak: true do
  let(:filename) { unique_id }
  let(:user) { create :ss_user, uid: unique_id }
  # request spec でシラサギへアクセスする URL のオリジン（rack-test の既定）
  let(:host) { "http://www.example.com" }
  let(:realm) { create_keycloak_realm(usernames: [user.email], issuers: keycloak_sp_issuers(filename, host: host)) }

  before do
    create_keycloak_saml_auth(realm: realm, filename: filename, force_authn_state: "enabled")
  end

  # SAML の init を呼び、IdP へのリダイレクト先を返す
  def saml_init
    get sns_login_saml_path(id: filename)
    expect(response.status).to eq 302
    response.location
  end

  def relay_state_of(sso_url)
    Rack::Utils.parse_query(URI(sso_url).query)["RelayState"]
  end

  def logged_in?
    get sns_mypage_path
    response.status == 200
  end

  context "when a valid response is posted" do
    it do
      saml = keycloak_saml_post_form(saml_init, user.email)

      post URI(saml[:action]).path, params: saml[:params]
      expect(response.status).to eq 303
      # ログインは、リダイレクト先の finish（init を実行したブラウザかどうかを照合する）で完了する
      follow_redirect!
      expect(response.status).to eq 302
      expect(logged_in?).to be_truthy
    end
  end

  context "when the same response is posted twice (replay)" do
    it do
      saml = keycloak_saml_post_form(saml_init, user.email)
      post URI(saml[:action]).path, params: saml[:params]
      expect(response.status).to eq 303

      # 攻撃者がアサーションと RelayState を盗んで、別のブラウザ（セッション）から送ったとする
      reset!
      post URI(saml[:action]).path, params: saml[:params]
      expect(response.status).to eq 404
      expect(logged_in?).to be_falsey
    end
  end

  context "when a response is posted with a RelayState of another AuthnRequest" do
    it do
      saml = keycloak_saml_post_form(saml_init, user.email)

      # 攻撃者が、盗んだアサーションを、自分で init して得た新しい RelayState と組み合わせて送ったとする
      reset!
      another_relay_state = relay_state_of(saml_init)
      expect(another_relay_state).not_to eq saml[:params]["RelayState"]

      post URI(saml[:action]).path, params: saml[:params].merge("RelayState" => another_relay_state)
      expect(response.status).to eq 200
      expect(logged_in?).to be_falsey

      # 使われた RelayState は、検証に失敗しても再利用できない
      post URI(saml[:action]).path, params: saml[:params].merge("RelayState" => another_relay_state)
      expect(response.status).to eq 404
    end
  end

  # IdP が認証の失敗を応答した場合、IdP の示すメッセージ（StatusMessage）をログイン画面に表示する。
  # IdP がこの応答を返す状況（認証の失敗など）を Keycloak で再現するのは難しいため、応答を組み立てて送る。
  context "when the IdP responds 'urn:oasis:names:tc:SAML:2.0:status:AuthnFailed'" do
    let(:status_message) { "Authentication Failed #{unique_id}" }

    def error_response(in_response_to)
      <<~XML
        <samlp:Response xmlns:samlp="urn:oasis:names:tc:SAML:2.0:protocol" xmlns:saml="urn:oasis:names:tc:SAML:2.0:assertion"
          ID="_#{SecureRandom.uuid}" Version="2.0" IssueInstant="#{Time.zone.now.utc.iso8601}"
          InResponseTo="#{in_response_to}" Destination="#{host}/.mypage/login/saml/#{filename}/consume">
          <saml:Issuer>#{SS::KeycloakSupport.base_url}/realms/#{realm}</saml:Issuer>
          <samlp:Status>
            <samlp:StatusCode Value="urn:oasis:names:tc:SAML:2.0:status:Responder">
              <samlp:StatusCode Value="urn:oasis:names:tc:SAML:2.0:status:AuthnFailed"/>
            </samlp:StatusCode>
            <samlp:StatusMessage>#{status_message}</samlp:StatusMessage>
          </samlp:Status>
        </samlp:Response>
      XML
    end

    it do
      state = relay_state_of(saml_init)
      sso_token = SS::SSOToken.where(token: state).first

      post "/.mypage/login/saml/#{filename}/consume",
        params: { "SAMLResponse" => Base64.strict_encode64(error_response(sso_token.saml_request_id)), "RelayState" => state }
      expect(response.status).to eq 200
      expect(response.parsed_body.css(".error-message").text).to include(status_message)
      expect(logged_in?).to be_falsey
      expect(SS::SSOToken.where(token: state).count).to eq 0
    end
  end

  context "when RelayState is not issued by SHIRASAGI" do
    it do
      saml = keycloak_saml_post_form(saml_init, user.email)

      reset!
      post URI(saml[:action]).path, params: saml[:params].merge("RelayState" => unique_id)
      expect(response.status).to eq 404
      expect(logged_in?).to be_falsey
    end
  end
end
