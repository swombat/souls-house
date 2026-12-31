source "https://rubygems.org"

# Use only the Rails components the app needs, without Action Mailbox or Action Text.
rails_version = ["~> 8.1.4", ">= 8.1.4.1"] # 8.1.4.1: 21 security advisories (Active Storage FFmpeg disclosure, proxy streaming)
gem "actioncable", rails_version
gem "actionmailer", rails_version
gem "actionpack", rails_version
gem "actionview", rails_version
gem "activejob", rails_version
gem "activemodel", rails_version
gem "activerecord", rails_version
gem "activestorage", rails_version
gem "activesupport", rails_version
gem "railties", rails_version

# State machines for Ruby objects and persisted Active Record lifecycles.
gem "state_machines", "~> 0.306.1"
gem "state_machines-activerecord", "~> 0.305.0"

# Resilience patterns: rate limiting, retries with backoff, circuit breaking,
# and gated feature rollout.
gem "throttle_machines"
gem "chrono_machines"
gem "breaker_machines"
gem "star_gates"

# Expose application version and environment information.
gem "rails_app_version", "~> 1.5"
# Use pg as the database for Active Record
gem "pg", "~> 1.7"
# Use the Puma web server [https://github.com/puma/puma]
gem "puma", ">= 6.6.0"
# Build JSON APIs with ease [https://github.com/rails/jbuilder]
gem "jbuilder"
# Validate the registrable-domain boundary of optional untrusted stone hosting.
gem "public_suffix", "~> 7.1"

# Use Active Model has_secure_password [https://guides.rubyonrails.org/active_model_basics.html#securepassword]
# gem "bcrypt", "~> 3.1.7"

# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
gem "tzinfo-data", platforms: %i[ windows jruby ]

# Use the database-backed adapters for Rails.cache, Active Job, and Action Cable
gem "solid_cache"
gem "solid_queue", "~> 1.7.2"
gem "solid_cable", "~> 3.0", ">= 3.0.12" # Fix the broadcast/disconnect deadlock (rails/solid_cable#72).
gem "websocket-driver", ">= 0.9.2", require: false # GHSA-pf93-24xc-xgxc: disable legacy draft-75/76 framing and cap buffered data.
gem "rack", ">= 3.2.9" # GHSA-frgv-948x-h96g, GHSA-r243-pfwh-7rpx (+3 3.2.9 advisories): multipart header/boundary/charset and query-parser fixes.

# Reduces boot times through caching; required in config/boot.rb
gem "bootsnap", require: false

# Deploy this application anywhere as a Docker container [https://kamal-deploy.org]
gem "kamal", "~> 2.13.0", require: false

# Account archives are zip files (Accounts::Portability::Archive). Declared here because
# it otherwise only arrives through selenium-webdriver, a test gem.
gem "rubyzip", "~> 3.10", ">= 3.10.2", require: false

# Add HTTP asset caching/compression and X-Sendfile acceleration to Puma [https://github.com/basecamp/thruster/]
gem "thruster", require: false

# Use Active Storage variants [https://guides.rubyonrails.org/active_storage_overview.html#transforming-images]
gem "image_processing", "~> 2.3.4"
gem "ruby-vips", "~> 2.3.0"

# Resource-limited PDF reads and page rendering in the native worker.
gem "imprimatur", "0.10.0"

# Use Amazon S3 for Active Storage in production
gem "aws-sdk-s3", require: false

group :development, :test do
  # POSIX foreground-terminal ownership for the local instance supervisor.
  gem "fiddle", "~> 1.1", require: false

  # See https://guides.rubyonrails.org/debugging_rails_applications.html#debugging-with-the-debug-gem
  gem "debug", platforms: %i[ mri windows ], require: "debug/prelude"

  # Static analysis for security vulnerabilities [https://brakemanscanner.org/]
  gem "brakeman", require: false

  # Omakase Ruby styling [https://github.com/rails/rubocop-rails-omakase/]
  gem "rubocop-rails-omakase", require: false
  # Ruby 4 targets and Prism's consolidated translation parser need these floors.
  gem "rubocop", ">= 1.82.0", require: false
  gem "rubocop-ast", ">= 1.49.0", require: false

  # For testing email sending
  gem "letter_opener"

  # For testing external API calls
  gem "vcr"
  gem "webmock"
  # Ruby 4 removed CGI.parse from core; vcr 6.3 still calls it
  gem "cgi"
end

group :development do
  gem "state_machines-mermaid", "~> 0.4.0"

  # Use console on exceptions pages [https://github.com/rails/web-console]
  gem "web-console"
end

group :test do
  gem "minitest", "~> 6.1"
  # Minitest 6 moved Minitest::Mock and Object#stub into their own gem.
  gem "minitest-mock"
  # Test runner used by bin/test and CI: forked workers, class scheduling,
  # timeouts and flaky-test retries. `bin/rails test` still works as a fallback.
  gem "padded_cell", "~> 0.5.1"

  # Use system testing [https://guides.rubyonrails.org/testing.html#system-testing]
  gem "capybara"
  gem "selenium-webdriver"
end

gem "inertia_rails", "~> 3.24"

gem "vite_rails", "~> 3.11"

gem "bcrypt", "~> 3.1"

gem "js-routes", "~> 2.4"

gem "csv"
gem "hashids"

gem "ruby-openai"

gem "pagy", "~> 43.9.0"

gem "active_storage_validations"

gem "redcarpet"

gem "honeybadger", "~> 6.10"

# Soft delete support
gem "discard", "~> 2.0"

# Version history for edited-in-place items (Field notes first)
gem "paper_trail", "~> 17.0"
gem "doorkeeper", "6.0.0"

gem "stripe", "~> 22.0"

gem "async", "~> 2.46"
