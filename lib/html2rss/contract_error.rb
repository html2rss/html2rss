# frozen_string_literal: true

module Html2rss
  ##
  # Base for programmer errors: a value object built from wrong parts (each owner's +InvalidError+) or a
  # component breaking its contract ({AutoSource::ScraperContractError}). It is deliberately not an
  # {Error}: +rescue Html2rss::Error+ never catches a bug, and a +rescue StandardError+ in +lib/+
  # re-raises it first.
  class ContractError < StandardError; end
end
