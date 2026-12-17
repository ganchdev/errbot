# frozen_string_literal: true

source "https://rubygems.org"

ruby file: ".ruby-version"

gem "importmap-rails", "2.2.3"
gem "jbuilder", "2.15.1"
gem "propshaft", "1.3.2"
gem "puma", "8.2.0"
gem "rails", github: "rails/rails", branch: "main"
gem "sqlite3", "2.10.2"
gem "stimulus-rails", "1.3.4"
gem "tailwindcss-rails", "4.7.0"
gem "turbo-rails", "2.0.23"
gem "view_component", "~> 4.25.0"

gem "tzinfo-data", platforms: [:windows, :jruby]

gem "solid_cable", "4.1.0"
gem "solid_cache", "1.0.10"
gem "solid_queue", "1.7.2"

gem "bootsnap", "1.27.0", require: false

gem "omniauth", "2.4.3"
gem "omniauth-google-oauth2", "1.2.3"
gem "omniauth-rails_csrf_protection", "2.0.1"

gem "dotenv-rails", "3.2.0"

gem "annotaterb", "4.26.0"

gem "thruster", "0.1.29", require: false

gem "image_processing", "2.3.1"
gem "ruby-vips", "2.3.0", require: false

group :development, :test do
  gem "brakeman", "8.1.1", require: false
  gem "bundler-audit", "0.9.3", require: false
  gem "debug", "1.12.0", platforms: [:mri, :windows], require: "debug/prelude"
end

group :development do
  gem "rubocop", "1.93.0", require: false
  gem "web-console", "4.3.0"
end

group :test do
  gem "capybara", "3.40.0"
  gem "minitest-mock"
  gem "selenium-webdriver", "4.55.0"
end
