# frozen_string_literal: true

require 'fileutils'

module Html2rss
  module Registry
    class LocalBundle
      ##
      # Owns the write transaction of a {LocalBundle}: an exclusive +flock+ on +<dir>.lock+, a staged copy of the
      # directory the block mutates, and an atomic swap of the copy in, so a reader sees the old bundle or the
      # new one, never a manifest that disagrees with its files. A raise in the block leaves the directory
      # untouched. The swap renames the directory itself, so it must not be a mount point.
      class Swap
        # @param directory [String] absolute bundle directory
        def initialize(directory)
          @directory = directory
        end

        ##
        # @yieldparam stage [String] the staged copy of the directory (empty when it does not exist yet)
        # @return [Object] the block's value
        # @raise [UnswappableDirectoryError] when the directory cannot be renamed (EBUSY, EXDEV)
        def call
          FileUtils.mkdir_p(File.dirname(@directory))
          File.open("#{@directory}.lock", File::CREAT | File::RDWR) do |lock|
            lock.flock(File::LOCK_EX)
            recover_crashed_swap
            stage = stage_copy
            yield(stage).tap { swap_in(stage) }
          ensure
            FileUtils.rm_rf(stage) if stage
          end
        end

        private

        def stage_copy
          stage = "#{@directory}.staging-#{Process.pid}"
          File.directory?(@directory) ? FileUtils.cp_r(@directory, stage, preserve: true) : FileUtils.mkdir_p(stage)
          stage
        end

        # A crash between the two renames leaves only +.old-*+: put it back. Then drop every leftover sibling.
        def recover_crashed_swap
          old = siblings('.old-').max_by { File.mtime(_1) }
          File.rename(old, @directory) if old && !File.exist?(@directory)
          (siblings('.old-') + siblings('.staging-')).each { FileUtils.rm_rf(_1) }
        end

        def siblings(infix)
          parent = File.dirname(@directory)
          prefix = File.basename(@directory) + infix
          Dir.children(parent).select { _1.start_with?(prefix) }.map { File.join(parent, _1) }
        end

        def swap_in(stage)
          old = "#{@directory}.old-#{Process.pid}"
          File.rename(@directory, old) if File.exist?(@directory)
          rename_or_restore(stage, old)
          FileUtils.rm_rf(old)
        rescue Errno::EBUSY, Errno::EXDEV
          raise UnswappableDirectoryError,
                "Cannot replace #{@directory}; mount the parent directory, not the bundle directory."
        end

        def rename_or_restore(stage, old)
          File.rename(stage, @directory)
        rescue SystemCallError
          File.rename(old, @directory) if File.exist?(old)
          raise
        end
      end
    end
  end
end
