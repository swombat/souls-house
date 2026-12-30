# The technical self-hosting guide (/self-host/technical), rendered from
# public/self-host.md for readers without JavaScript. Section anchors match
# app/frontend/pages/self-host-technical.svelte so table-of-contents and
# fragment links resolve the same way in both views.
class SelfHostGuide

  PATH = Rails.public_path.join("self-host.md")

  class << self

    def rendered(path: PATH)
      if path == PATH
        mtime = path.mtime
        cached_mtime, cached_result = @cached
        return cached_result if cached_mtime == mtime && cached_result

        result = build_rendered(path)
        @cached = [ mtime, result ]
        return result
      end

      build_rendered(path)
    end

    private

    def build_rendered(path)
      raw_html = Redcarpet::Markdown.new(
        Redcarpet::Render::HTML.new(filter_html: true, safe_links_only: true),
        autolink: true,
        no_intra_emphasis: true,
        tables: true,
        fenced_code_blocks: true
      ).render(path.read.strip)

      fragment = Nokogiri::HTML.fragment(raw_html)
      sections = []
      fragment.css("h1, h2, h3, h4, h5, h6").each do |heading|
        id = heading.text.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-|-\z/, "")
        heading["id"] = id
        sections << { id: id.freeze, title: heading.text.freeze }.freeze if heading.name == "h2"
      end

      { sections: sections.freeze, body_html: fragment.to_html.freeze }.freeze
    end

  end

end
