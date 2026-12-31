# frozen_string_literal: true

require "net/http"
require "uri"

module Kotoshu
  module Integrity
    # Thin wrapper around Net::HTTP so manifest fetches are testable
    # without the network. Returns response body as a String on 2xx,
    # nil on 404/410 (so callers can treat "manifest not published yet"
    # as graceful degradation), and raises on other errors.
    module NetHTTP
      class << self
        def get(url, redirect_limit: 3)
          if Kotoshu.configuration.offline
            raise HttpError,
                  "GET #{url} refused: offline mode is enabled (KOTOSHU_OFFLINE=1)"
          end

          uri = URI(url)
          raise ArgumentError, "Only http/https supported: #{url}" unless
            ["http", "https"].include?(uri.scheme)

          http = Net::HTTP.new(uri.host, uri.port)
          http.use_ssl = (uri.scheme == "https")
          http.open_timeout = 10
          http.read_timeout = 30
          http.write_timeout = 30

          request = Net::HTTP::Get.new(uri.request_uri)
          response = http.request(request)

          case response
          when Net::HTTPSuccess
            response.body
          when Net::HTTPNotFound, Net::HTTPGone
            nil
          when Net::HTTPRedirection
            raise TooManyRedirects if redirect_limit.zero?

            # Location may be relative (e.g. Hugging Face's CDN
            # redirects to /api/resolve-cache/...): resolve it against
            # the request URL before following.
            location = URI.join(url, response["location"]).to_s
            get(location, redirect_limit: redirect_limit - 1)
          else
            raise HttpError, "GET #{url} failed: #{response.code} #{response.message}"
          end
        end
      end

      class HttpError < StandardError; end
      class TooManyRedirects < StandardError; end
    end
  end
end
