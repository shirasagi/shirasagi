class SS::SSOToken
  include SS::Document

  field :token, type: String
  field :ref, type: String
  field :login_path, type: String
  # SAML の AuthnRequest の ID。consume で InResponseTo と照合する
  field :saml_request_id, type: String
  # トークンを発行したブラウザに保存した秘密値（Cookie）の SHA-256 ダイジェスト。
  # SAML のログインの完了時（finish）に照合し、別のブラウザで発行されたトークン（RelayState）を使えないようにする
  field :browser_binding_digest, type: String
  # SAML の consume で応答の検証に成功し、ログインの完了（finish）を待っている状態のトークンが持つ値。
  #   saml_relay_state: init で発行したトークン（RelayState）。ブラウザの Cookie を探すのに使う
  #   saml_user_id: 応答で認証された利用者の ID
  field :saml_relay_state, type: String
  field :saml_user_id, type: Integer
  # OpenID Connect の init で発行した nonce。コールバックで ID トークンの nonce と照合する
  field :oidc_nonce, type: String
  # OpenID Connect のコールバックで応答の検証に成功し、ログインの完了（finish）を待っている状態のトークンが持つ値。
  #   oidc_state: init で発行したトークン（state）。ブラウザの Cookie を探すのに使う
  #   oidc_user_id: 応答で認証された利用者の ID
  field :oidc_state, type: String
  field :oidc_user_id, type: Integer
  belongs_to :auth_setting, polymorphic: true

  validates :token, presence: true, uniqueness: true

  class << self
    def new_token(extra_attrs = nil)
      attr = { token: SecureRandom.urlsafe_base64(12) }
      attr.merge!(extra_attrs) if extra_attrs.present?

      self.new(attr)
    end

    def create_token!(extra_attrs = nil)
      token = new_token(extra_attrs)
      token.save!
      token
    end

    def and_unavailable
      all.where(created: { "$lt" => Time.zone.now.to_i - Sys::Auth::Base::READY_STATE_EXPIRES_IN })
    end
  end

  def self.digest_browser_binding(value)
    Digest::SHA256.hexdigest(value.to_s)
  end

  def browser_binding_match?(value)
    return false if browser_binding_digest.blank? || value.blank?

    ActiveSupport::SecurityUtils.secure_compare(browser_binding_digest, self.class.digest_browser_binding(value))
  end

  def available?
    created.to_i + Sys::Auth::Base::READY_STATE_EXPIRES_IN >= Time.zone.now.to_i
  end
end
