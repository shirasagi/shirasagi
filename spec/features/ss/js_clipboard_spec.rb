require 'spec_helper'

describe "js_clipboard", type: :feature, dbscope: :example, js: true do
  # 受信メールの差出人アドレスなど、外部から与えられた値を SS_Clipboard に渡しても
  # HTML として解釈されないこと（XSS が起きないこと）を確認する
  let(:payload) { %("</textarea><img src=x class="xss-probe" onerror="window.__ssXss=true">"@evil.example) }

  before do
    visit sns_login_path
    wait_for_js_ready
    page.execute_script("window.__ssXss = false; window.alert = function() {};")
  end

  describe ".copy" do
    it do
      page.execute_script("SS_Clipboard.copy(arguments[0]);", payload)
      sleep 0.5

      expect(page.evaluate_script("window.__ssXss")).to be_falsey
      expect(page).to have_no_css("img.xss-probe", visible: false)
    end
  end

  describe ".renderCopy" do
    let(:payload) { %(a'><img src=x class="xss-probe" onerror="window.__ssXss=true">) }

    it do
      script = <<~SCRIPT
        var $el = $("<div class='js-clipboard-copy'></div>").text(arguments[0]);
        $("body").append($el);
        SS_Clipboard.renderCopy();
      SCRIPT
      page.execute_script(script, payload)
      sleep 0.5

      expect(page.evaluate_script("window.__ssXss")).to be_falsey
      expect(page).to have_no_css("img.xss-probe", visible: false)
      expect(page.evaluate_script("$('.js-clipboard-copy .clipboard-copy-button').attr('data-text')")).to eq payload
    end
  end
end
