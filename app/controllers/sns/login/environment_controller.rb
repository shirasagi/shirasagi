class Sns::Login::EnvironmentController < ApplicationController
  include Sns::BaseFilter
  include Sns::LoginFilter

  skip_before_action :verify_authenticity_token, raise: false, only: :consume
  skip_before_action :logged_in?
  before_action :set_item

  model Sys::Auth::Environment

  private

  def set_item
    @item ||= @model.find_by(filename: params[:id])
    raise "404" if @item.blank?
    # 無効にした設定では、ログインさせない（ログイン画面に表示されない設定の URL を直接開いた場合も含む）
    raise "404" if @item.state != "enabled"
  end

  public

  def login
    key = @item.keys.find do |key|
      request.env[key].present?
    end
    if key.blank?
      render_login nil, nil
      return
    end

    uid_or_email = request.env[key]
    user = SS::User.uid_or_email(uid_or_email).and_enabled.and_unlocked.first
    if user.blank?
      render_login nil, nil
      return
    end

    render_login user, nil, session: true, login_path: sns_login_path
  end
end
