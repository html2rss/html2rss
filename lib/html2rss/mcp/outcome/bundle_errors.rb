# frozen_string_literal: true

module Html2rss
  module MCP
    class Outcome
      ##
      # The one fix for each local-bundle error (+apply save+, +feeds+, +remove+). These tools may have no URL,
      # so none of this guidance mentions one.
      module BundleErrors
        # Error class name => fix; +feeds+ and +remove+ have no +save+ to retry without.
        GUIDANCE = {
          'Html2rss::Registry::LocalBundle::IdCollisionError' => 'Pass a different `id` or `force: true`.',
          'Html2rss::Registry::LocalBundle::InvalidIdError' =>
            "Pass an `id` matching #{Config::Validator::REGISTRY_ID_FORMAT.inspect} with no empty or dot-only " \
            'path segment.',
          'Html2rss::Registry::LocalBundle::UnknownIdError' => 'Call `feeds` to list ids.',
          'Html2rss::Curation::LocalFeeds::NotConfiguredError' => 'Set HTML2RSS_REGISTRY_DIR to the bundle directory.'
        }.freeze

        # {Curation::LocalFeeds::NotConfiguredError} on +apply+, which can also drop +save+.
        APPLY_NOT_CONFIGURED = 'Set HTML2RSS_REGISTRY_DIR, or retry without `save`.'

        module_function

        ##
        # @param error [Exception]
        # @param tool [String, nil] the tool that raised
        # @return [String, nil] the fix, nil for any other error
        def guidance(error, tool)
          return APPLY_NOT_CONFIGURED if tool == 'apply' && error.instance_of?(Curation::LocalFeeds::NotConfiguredError)

          GUIDANCE[error.class.name]
        end
      end
    end
  end
end
