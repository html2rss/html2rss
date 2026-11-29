# frozen_string_literal: true

##
# Policy redirect-hop checks from a public page, for network policy specs.
module RedirectHopHelpers
  ##
  # @param resolver [#each_address] DNS resolver for the policy
  # @param target [String] redirect destination
  # @param allow [Boolean] whether the policy allows private networks
  # @return [void]
  # @raise [Html2rss::RequestService::PrivateNetworkDenied] when the hop is denied
  def redirect_hop(resolver, target, allow:)
    page = Html2rss::Url.from_absolute('https://example.com/feed')
    Html2rss::RequestService::Policy.new(resolver:, allow_private_networks: allow)
                                    .validate_redirect!(from_url: page, to_url: Html2rss::Url.from_absolute(target),
                                                        origin_url: page, relation: :initial)
  end
end
