require 'spec_helper'

# 署名済み Assertion の SubjectConfirmationData/@InResponseTo を照合していることを確認する。
#
# IdP が Assertion にだけ署名する構成では、外側の <samlp:Response> は改ざんできる。
# 盗んだ Assertion（IdP 起点 SSO で発行されたものなど、InResponseTo を含まないもの）を、攻撃者が自分で init して得た
# AuthnRequest の ID を InResponseTo に設定した Response で包み直して送っても、受理しないことを確認する。
#
# また、InResponseTo・有効期間・Recipient を同じ SubjectConfirmationData でまとめて確認していることを確認する。
# ruby-saml はいずれか 1 つの SubjectConfirmationData が条件を満たせば成功とするため、
# 「InResponseTo はないが有効な要素」と「InResponseTo は一致するが無効な要素」を組み合わせた Assertion は、
# 要素ごとに別々に確認すると受理されてしまう。
#
# Keycloak でこのような Assertion を発行させるのは難しいため、テスト用の鍵と証明書で IdP の応答を組み立てて送る。
describe "sns/login/saml#consume", type: :request, dbscope: :example do
  include_context "saml test idp"

  let(:filename) { unique_id }
  let(:user) { create :ss_user, uid: unique_id }

  context "when the signed assertion has InResponseTo of the AuthnRequest" do
    it do
      state, request_id = saml_init
      post_consume(valid_response(request_id), state)
      expect(response.status).to eq 303
      follow_redirect!
      expect(response.status).to eq 302
      expect(logged_in?).to be_truthy
    end
  end

  context "when the signed assertion has no InResponseTo (e.g. IdP-initiated) and is wrapped in a forged response" do
    it do
      # 攻撃者は自分で init して得た AuthnRequest の ID を、外側の Response の InResponseTo に設定する
      state, request_id = saml_init
      post_consume(unsigned_response(signed_assertion(in_response_to: nil), in_response_to: request_id), state)
      expect(response.status).to eq 200
      expect(logged_in?).to be_falsey
    end
  end

  context "when the signed assertion has InResponseTo of another AuthnRequest and is wrapped in a forged response" do
    it do
      # 被害者の AuthnRequest に対して発行された Assertion を盗んだとする
      _victim_state, victim_request_id = saml_init
      assertion = signed_assertion(in_response_to: victim_request_id)

      reset!
      state, request_id = saml_init
      post_consume(unsigned_response(assertion, in_response_to: request_id), state)
      expect(response.status).to eq 200
      expect(logged_in?).to be_falsey
    end
  end

  # ruby-saml の検証を通す要素（InResponseTo はないが、有効期間と Recipient は有効）
  let(:confirmation_without_in_response_to) { { in_response_to: nil } }

  def post_assertion_with(state, request_id, subject_confirmations)
    assertion = signed_assertion(in_response_to: request_id, subject_confirmations: subject_confirmations)
    post_consume(unsigned_response(assertion, in_response_to: request_id), state)
  end

  context "when the subject confirmation with InResponseTo is expired" do
    it do
      state, request_id = saml_init
      post_assertion_with(state, request_id, [
        confirmation_without_in_response_to,
        { in_response_to: request_id, not_on_or_after: 1.minute.ago }
      ])
      expect(response.status).to eq 200
      expect(logged_in?).to be_falsey
    end
  end

  context "when the subject confirmation with InResponseTo is not yet valid" do
    it do
      state, request_id = saml_init
      post_assertion_with(state, request_id, [
        confirmation_without_in_response_to,
        { in_response_to: request_id, not_before: 10.minutes.from_now }
      ])
      expect(response.status).to eq 200
      expect(logged_in?).to be_falsey
    end
  end

  context "when the subject confirmation with InResponseTo has another Recipient" do
    it do
      state, request_id = saml_init
      post_assertion_with(state, request_id, [
        confirmation_without_in_response_to,
        { in_response_to: request_id, recipient: acs_url_of(unique_id) }
      ])
      expect(response.status).to eq 200
      expect(logged_in?).to be_falsey
    end
  end

  # 有効で InResponseTo も一致する要素が 1 つあれば、ほかの要素があっても受け入れる
  context "when one of the subject confirmations is valid and has InResponseTo of the AuthnRequest" do
    it do
      state, request_id = saml_init
      post_assertion_with(state, request_id, [
        { in_response_to: request_id, not_on_or_after: 1.minute.ago },
        { in_response_to: request_id }
      ])
      expect(response.status).to eq 303
      follow_redirect!
      expect(response.status).to eq 302
      expect(logged_in?).to be_truthy
    end
  end
end
