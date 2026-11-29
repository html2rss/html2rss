# frozen_string_literal: true

module Html2rss
  module Registry
    module Archive
      ##
      # Allowlist of tar entry types: regular files and directories only.
      #
      # @api private
      module EntryType
        # Typeflags of regular files.
        FILE_FLAGS = ['0', "\0"].freeze
        # Typeflag of directories.
        DIRECTORY_FLAG = '5'
        # Display names of explicitly rejected typeflags.
        NAMES = {
          '1' => 'Hard link', '2' => 'Symlink', '3' => 'Character device', '4' => 'Block device', '6' => 'FIFO'
        }.freeze

        ##
        # @param entry [Gem::Package::TarReader::Entry]
        # @return [void]
        # @raise [ArchiveError] for any other type, or a directory declaring content
        def self.reject_unsupported!(entry)
          flag = entry.header.typeflag
          return if FILE_FLAGS.include?(flag)
          return reject_content!(entry) if flag == DIRECTORY_FLAG

          kind = NAMES.fetch(flag) { "Entry type #{flag.inspect}" }
          raise ArchiveError, "#{kind} not allowed: #{entry.full_name}"
        end

        ##
        # @param entry [Gem::Package::TarReader::Entry]
        # @return [void]
        def self.reject_content!(entry)
          return unless entry.size.positive?

          raise ArchiveError, "Directory with content not allowed: #{entry.full_name}"
        end
        private_class_method :reject_content!
      end
    end
  end
end
