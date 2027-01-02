require_relative "boot"

require "rails"
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
require "active_storage/engine"
require "action_controller/railtie"
require "action_mailer/railtie"
require "action_view/railtie"
require "action_cable/engine"
require "rails/test_unit/railtie"

LocalInstance.current.configure!

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)
require_relative "stone_hosting"
StoneHosting.validate!

module SoulsHouse
  class Application < Rails::Application

    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.0
    config.middleware.insert_before 0, StoneHosting::Boundary

    # Gzips only what CompressedWhenPublic marked, so nothing else, streams
    # included, goes through it. Outside the ETag middleware: a 304 stays a 304.
    config.middleware.insert_after Rack::Head, Rack::Deflater, sync: false,
      if: ->(env, *) { env["souls_house.compressible"] }

    if LocalInstance.current.local?
      config.middleware.use LocalInstance::Middleware
      config.session_store :cookie_store, key: LocalInstance.current.cookie("_souls_house_session")
    end

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks house]) # lib/house is bin/house tooling, loaded by hand, not by the app

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # Preserve the pre-1.5 Solid Queue behavior for schedules without a zone.
    config.solid_queue.time_zone = nil
    # config.eager_load_paths << Rails.root.join("extras")
    #
    ## Disable unnecessary files when generating
    config.generators do |g|
      g.helper false               # No helper files
      g.assets false               # No CSS/JS assets
      g.view_specs false           # No view tests
      g.helper_specs false         # No helper tests
      g.routing_specs false        # No routing tests
      g.test_framework nil         # No test framework
      g.fixture_replacement nil    # No fixtures
      g.template_engine nil        # No views/templates
    end

  end
end
