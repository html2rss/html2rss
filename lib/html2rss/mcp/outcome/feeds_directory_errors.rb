# frozen_string_literal: true

module Html2rss
  module MCP
    class Outcome
      ##
      # The one fix for each feeds-directory error (+apply save+, +feeds+, +remove+). These tools may have no URL,
      # so none of this guidance mentions one.
      module FeedsDirectoryErrors
        # Error class => fix; +feeds+ and +remove+ have no +save+ to retry without.
        GUIDANCE = {
          FeedsDirectory::IdCollision => 'Pass a different `id` or `force: true`.',
          FeedsDirectory::InvalidId => 'Pass an `id` that fits the format the error message states.',
          FeedsDirectory::UnknownId => 'The next call is `feeds`, which lists the saved ids; then call the tool ' \
                                       'again with one of them.',
          Registry::InvalidManifest => 'Delete manifest.json in the feeds directory, then save or import again; ' \
                                       'the config files are untouched.',
          Curation::LocalFeeds::NotConfigured => 'Set HTML2RSS_FEEDS_DIR to the feeds directory.'
        }.freeze

        # {Curation::LocalFeeds::NotConfigured} on +apply+, which can also drop +save+.
        APPLY_NOT_CONFIGURED = 'Set HTML2RSS_FEEDS_DIR, or retry without `save`.'

        module_function

        ##
        # @param error [Exception]
        # @param tool [String, nil] the tool that raised
        # @return [String, nil] the fix, nil for any other error
        def guidance(error, tool)
          return APPLY_NOT_CONFIGURED if tool == 'apply' && error.instance_of?(Curation::LocalFeeds::NotConfigured)

          GUIDANCE[error.class]
        end
      end
    end
  end
end
