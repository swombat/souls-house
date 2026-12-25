require "test_helper"

class SelfHostGuideTest < ActiveSupport::TestCase

  test "renders public/self-host.md with section anchors matching self-host-technical.svelte" do
    rendered = SelfHostGuide.rendered

    assert_includes rendered[:sections], { id: "begin-with-the-operator", title: "Begin with the operator" }
    assert_includes rendered[:sections], { id: "1-choose-a-machine", title: "1. Choose a machine" }
    assert_includes rendered[:sections], { id: "5-deploy-the-operator-s-always-on-house", title: "5. Deploy the operator's always-on house" }

    doc = Nokogiri::HTML.fragment(rendered[:body_html])
    rendered[:sections].each do |section|
      heading = doc.at_css("h2##{section[:id]}")
      assert heading, "expected h2##{section[:id]} in rendered guide"
      assert_equal section[:title], heading.text
    end
    assert doc.at_css("h3#containers-today-vms-when-you-explicitly-enable-them")
  end

  test "filters raw HTML and unsafe links when rendering a custom path" do
    Tempfile.create([ "self-host-guide", ".md" ]) do |file|
      file.write("## Step one\n\n<script>alert(1)</script>\n\n[bad](javascript:alert(1)) and [good](/self-host)\n")
      file.flush

      rendered = SelfHostGuide.rendered(path: Pathname(file.path))
      assert_equal [ { id: "step-one", title: "Step one" } ], rendered[:sections]
      refute_includes rendered[:body_html], "<script>"
      refute_includes rendered[:body_html], "javascript:"
      assert_includes rendered[:body_html], 'href="/self-host"'
    end
  end

end
