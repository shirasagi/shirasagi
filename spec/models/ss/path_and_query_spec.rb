require 'spec_helper'

describe SS do
  describe ".path_and_query" do
    it do
      expect(SS.path_and_query("/a?b=1")).to eq "/a?b=1"
      expect(SS.path_and_query("//evil.com/x")).to eq "/x"
      expect(SS.path_and_query("/\\evil.com")).to eq "/evil.com"
      expect(SS.path_and_query('\\evil.com')).to eq "/evil.com"   # \evil.com
      expect(SS.path_and_query('\\\\evil.com')).to eq "/evil.com" # \\evil.com
      expect(SS.path_and_query('/\/evil.com')).to eq "/evil.com"
      expect(SS.path_and_query('\/evil.com')).to eq "/evil.com"
      expect(SS.path_and_query("/\t/evil.com")).to eq "/%09/evil.com"
      expect(SS.path_and_query("javascript:alert(1)")).to be_blank
      expect(SS.path_and_query("/docs/a\\b.html")).to eq "/docs/a\\b.html"
      expect(SS.path_and_query("///evil.com")).to eq "/evil.com"
      expect(SS.path_and_query("https://evil.com/a")).to eq "/a"
      expect(SS.path_and_query(nil)).to be_nil
      expect(SS.path_and_query("")).to be_nil
    end
  end
end
