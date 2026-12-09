# SAML の request spec で、Keycloak を使わずに IdP の応答を組み立てるための shared_context。
#
# テスト用の鍵と証明書を作り、それを IdP の証明書とする Sys::Auth::Saml を作る。
# Keycloak では再現が難しい応答（InResponseTo を含まない Assertion など）を送るテストで使う。
#
# 使う側で filename と user を定義すること。
# 応答を組み立てるヘルパーは、sp_filename に別の SAML 設定のファイル名を渡すと、その設定（SP）宛ての応答を組み立てる。
shared_context "saml test idp" do
  # request spec でシラサギへアクセスする URL のオリジン（rack-test の既定）
  let(:host) { "http://www.example.com" }
  let(:idp_entity_id) { "https://idp.example.jp/#{unique_id}" }
  let(:sp_entity_id) { sp_entity_id_of(filename) }
  let(:acs_url) { acs_url_of(filename) }

  let(:idp_key) { OpenSSL::PKey::RSA.new(2048) }
  let(:idp_cert) do
    cert = OpenSSL::X509::Certificate.new
    cert.version = 2
    cert.serial = 1
    cert.subject = cert.issuer = OpenSSL::X509::Name.parse("/CN=idp.example.jp")
    cert.public_key = idp_key.public_key
    cert.not_before = 1.day.ago
    cert.not_after = 1.year.from_now
    cert.sign(idp_key, OpenSSL::Digest.new("SHA256"))
    cert
  end

  before do
    Sys::Auth::Saml.create!(
      name: unique_id, filename: filename, entity_id: idp_entity_id, sso_url: "https://idp.example.jp/sso",
      name_id_format: "urn:oasis:names:tc:SAML:1.1:nameid-format:unspecified",
      x509_cert: SS::Crypto.encrypt(idp_cert.to_pem))
  end

  def sp_entity_id_of(sp_filename)
    "#{host}/.mypage/login/saml/#{sp_filename}"
  end

  def acs_url_of(sp_filename)
    "#{sp_entity_id_of(sp_filename)}/consume"
  end

  # SAML の init を呼び、RelayState と AuthnRequest の ID を返す
  def saml_init(url = sns_login_saml_path(id: filename))
    get url
    expect(response.status).to eq 302
    state = Rack::Utils.parse_query(URI(response.location).query)["RelayState"]
    [ state, SS::SSOToken.where(token: state).first.saml_request_id ]
  end

  def logged_in?
    get sns_mypage_path
    response.status == 200
  end

  def xml_time(time)
    time.utc.strftime("%Y-%m-%dT%H:%M:%SZ")
  end

  # IdP の鍵で署名した Assertion を返す。in_response_to が nil の場合、SubjectConfirmationData に InResponseTo を含めない。
  #
  # subject_confirmations に Hash の配列を渡すと、その数だけ SubjectConfirmation を作る。各 Hash のキー:
  #   in_response_to: InResponseTo（nil なら含めない）
  #   not_before: NotBefore（nil なら含めない）
  #   not_on_or_after: NotOnOrAfter（既定: 5 分後。nil なら含めない）
  #   recipient: Recipient（既定: sp_filename の設定の consume の URL。nil なら含めない）
  def signed_assertion(in_response_to:, sp_filename: filename, subject_confirmations: nil)
    now = Time.zone.now
    subject_confirmations ||= [{ in_response_to: in_response_to }]
    defaults = { not_on_or_after: now + 5.minutes, recipient: acs_url_of(sp_filename) }
    subject_confirmations_xml = subject_confirmations.map do |confirmation|
      attrs = defaults.merge(confirmation)
      subject_confirmation_xml(**attrs)
    end.join
    xml = <<~XML.gsub(/>\s+</, "><").strip
      <saml:Assertion xmlns:saml="urn:oasis:names:tc:SAML:2.0:assertion" ID="_#{SecureRandom.uuid}" Version="2.0" IssueInstant="#{xml_time(now)}">
        <saml:Issuer>#{idp_entity_id}</saml:Issuer>
        <saml:Subject>
          <saml:NameID Format="urn:oasis:names:tc:SAML:1.1:nameid-format:unspecified">#{user.uid}</saml:NameID>
          #{subject_confirmations_xml}
        </saml:Subject>
        <saml:Conditions NotBefore="#{xml_time(now - 1.minute)}" NotOnOrAfter="#{xml_time(now + 5.minutes)}">
          <saml:AudienceRestriction>
            <saml:Audience>#{sp_entity_id_of(sp_filename)}</saml:Audience>
          </saml:AudienceRestriction>
        </saml:Conditions>
        <saml:AuthnStatement AuthnInstant="#{xml_time(now)}" SessionIndex="_#{SecureRandom.uuid}">
          <saml:AuthnContext>
            <saml:AuthnContextClassRef>urn:oasis:names:tc:SAML:2.0:ac:classes:PasswordProtectedTransport</saml:AuthnContextClassRef>
          </saml:AuthnContext>
        </saml:AuthnStatement>
      </saml:Assertion>
    XML

    doc = XMLSecurity::Document.new(xml)
    doc.sign_document(idp_key, idp_cert, XMLSecurity::Document::RSA_SHA256, XMLSecurity::Document::SHA256)
    doc.root.to_s
  end

  def subject_confirmation_xml(in_response_to: nil, not_before: nil, not_on_or_after: nil, recipient: nil)
    attrs = {
      "InResponseTo" => in_response_to, "NotBefore" => not_before && xml_time(not_before),
      "NotOnOrAfter" => not_on_or_after && xml_time(not_on_or_after), "Recipient" => recipient
    }.compact.map { |name, value| %( #{name}="#{value}") }.join
    method = "urn:oasis:names:tc:SAML:2.0:cm:bearer"
    %(<saml:SubjectConfirmation Method="#{method}"><saml:SubjectConfirmationData#{attrs}/></saml:SubjectConfirmation>)
  end

  # 署名していない Response で Assertion を包む（攻撃者が自由に組み立てられる部分）
  #
  # テスト用の署名（ruby-saml の sign_document）は、正規化で samlp などの名前空間を含めるため（InclusiveNamespaces）、
  # samlp を宣言した要素の中に入れると署名が壊れる。そのため、protocol の名前空間には別の接頭辞（p）を使う。
  def unsigned_response(assertion, in_response_to:, sp_filename: filename)
    <<~XML.strip
      <p:Response xmlns:p="urn:oasis:names:tc:SAML:2.0:protocol" ID="_#{SecureRandom.uuid}" Version="2.0" IssueInstant="#{xml_time(Time.zone.now)}" InResponseTo="#{in_response_to}" Destination="#{acs_url_of(sp_filename)}"><saml:Issuer xmlns:saml="urn:oasis:names:tc:SAML:2.0:assertion">#{idp_entity_id}</saml:Issuer><p:Status><p:StatusCode Value="urn:oasis:names:tc:SAML:2.0:status:Success"/></p:Status>#{assertion}</p:Response>
    XML
  end

  # IdP が正規に返す応答（AuthnRequest に対応する、署名済み Assertion を含む応答）
  def valid_response(request_id, sp_filename: filename)
    unsigned_response(
      signed_assertion(in_response_to: request_id, sp_filename: sp_filename), in_response_to: request_id,
      sp_filename: sp_filename)
  end

  # origin を指定すると、そのオリジン（https://www.example.com など）へ送る
  def post_consume(xml, state, origin: "", sp_filename: filename)
    post "#{origin}/.mypage/login/saml/#{sp_filename}/consume",
      params: { "SAMLResponse" => Base64.strict_encode64(xml), "RelayState" => state }
  end
end
