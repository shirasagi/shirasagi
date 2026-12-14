module Sys::DbFilter
  extend ActiveSupport::Concern

  # サーバーサイド JavaScript を実行させる演算子
  PROHIBITED_OPERATORS = %w($where $function $accumulator).freeze

  # 1 クエリあたりの最大実行時間（ミリ秒）
  MAX_TIME_MS = 10_000

  included do
    # 無効時はログイン前に 404 とし、DB ツールの存在自体を見せない
    prepend_before_action :check_db_tool_enabled
    helper_method :db
  end

  def self.db_tool_enabled?
    config = SS.config.ss.db_tool
    config.present? && !config["disable"]
  end

  private

  def check_db_tool_enabled
    raise "404" unless Sys::DbFilter.db_tool_enabled?
  end

  def db
    @db ||= begin
      raise "403" unless @cur_user && @cur_user.sys_role_permissions["use_sys_db_tool"].to_i > 0
      Mongoid.default_client
    end
  end
end
