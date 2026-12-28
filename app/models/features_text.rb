# The words of the Features page (each feature's title and description) for the
# plain HTML that readers without JavaScript get, and for AboutSheet. The page
# itself reads them from
# app/frontend/lib/components/features/feature-list.js; this JSON is that file's
# text, and feature-list.test.js fails when it falls behind
# (`WRITE_FEATURES_TEXT=1 bun run test:unit --run feature-list` rewrites it).
class FeaturesText

  SOURCE = Rails.root.join("config/features_text.json")

  def self.all
    @all ||= JSON.parse(SOURCE.read).except("_comment").freeze
  end

end
