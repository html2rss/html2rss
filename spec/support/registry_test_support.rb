# frozen_string_literal: true

require 'openssl'
require 'fileutils'
require 'tmpdir'
require 'stringio'
require 'rubygems/package'
require 'zlib'
require 'yaml'

module RegistryTestSupport
  FIXTURE_ROOT = File.expand_path('../fixtures/registry', __dir__)
  VALID_BUNDLE = File.join(FIXTURE_ROOT, 'valid')
  TEST_KEY_ID = 'test-key'
  TEST_PRIVATE_KEY_PEM = File.read(File.join(FIXTURE_ROOT, 'test-key.pem')).freeze
  TEST_PRIVATE_KEY = OpenSSL::PKey.read(TEST_PRIVATE_KEY_PEM).freeze
  TEST_PUBLIC_KEY = OpenSSL::PKey.read(File.read(File.join(FIXTURE_ROOT, 'test-key.pub'))).freeze

  module_function

  def test_private_key = TEST_PRIVATE_KEY
  def test_public_key = TEST_PUBLIC_KEY
  def test_private_key_pem = TEST_PRIVATE_KEY_PEM

  def public_keys
    { TEST_KEY_ID => test_public_key }
  end

  def sign_manifest!(bundle_dir, manifest)
    Html2rss::Registry::Signer.sign!(manifest, key_pem: test_private_key_pem, bundle_dir:)
  end

  def write_manifest!(bundle_dir, manifest)
    File.write(File.join(bundle_dir, Html2rss::Registry::Manifest::MANIFEST_FILE), manifest.to_json)
    sign_manifest!(bundle_dir, manifest)
  end

  def build_fixture_manifest(bundle_dir: VALID_BUNDLE, registry_id: 'test', version: '1.0.0')
    relative_paths = bundled_config_paths(bundle_dir)
    file_index = Html2rss::Registry::Manifest.file_index(bundle_dir, relative_paths)
    Html2rss::Registry::Manifest.build(
      file_index:,
      registry_id:,
      version:,
      public_key_id: TEST_KEY_ID
    )
  end

  def bundled_config_paths(bundle_dir)
    Dir.glob(File.join(bundle_dir, 'configs', '**', '*.yml')).map do |absolute_path|
      absolute_path.delete_prefix("#{bundle_dir}/")
    end.sort
  end

  def manifest_relative_paths(bundle_dir) = bundled_config_paths(bundle_dir)

  ##
  # Yields a writable tmpdir copy of the valid fixture (never mutate shared fixtures).
  #
  # @yieldparam bundle_dir [String]
  # @return [void]
  def with_copied_valid_bundle
    Dir.mktmpdir('registry-valid-') do |tmpdir|
      FileUtils.cp_r(File.join(VALID_BUNDLE, '.'), tmpdir)
      write_manifest!(tmpdir, build_fixture_manifest(bundle_dir: tmpdir))
      yield tmpdir
    end
  end

  ##
  # Writable tmpdir copy of the valid fixture; remove it with +FileUtils.remove_entry+.
  #
  # @return [String] bundle_dir
  def copy_valid_bundle
    Dir.mktmpdir('registry-valid-').tap do |tmpdir|
      FileUtils.cp_r(File.join(VALID_BUNDLE, '.'), tmpdir)
      write_manifest!(tmpdir, build_fixture_manifest(bundle_dir: tmpdir))
    end
  end

  ##
  # Rewrites +registry.aliases+ of the news config and re-signs the bundle.
  #
  # @param bundle_dir [String]
  # @param aliases [Array<String>]
  # @return [void]
  def alias_news_config!(bundle_dir, aliases)
    config_path = File.join(bundle_dir, 'configs/example.com/news.yml')
    yaml = YAML.safe_load_file(config_path)
    yaml['registry']['aliases'] = aliases
    File.write(config_path, YAML.dump(yaml))
    write_manifest!(bundle_dir, build_fixture_manifest(bundle_dir:))
  end

  ##
  # Copies the news config to a second path (same registry.id) and re-signs the bundle.
  #
  # @param bundle_dir [String]
  # @return [void]
  def duplicate_news_config!(bundle_dir)
    duplicate_config = File.join(bundle_dir, 'configs/duplicate.com/news.yml')
    FileUtils.mkdir_p(File.dirname(duplicate_config))
    FileUtils.cp(File.join(bundle_dir, 'configs/example.com/news.yml'), duplicate_config)
    write_manifest!(bundle_dir, build_fixture_manifest(bundle_dir:))
  end

  def with_invalid_bundle
    Dir.mktmpdir('registry-invalid-') do |dir|
      write_invalid_config!(dir)
      write_manifest!(dir, invalid_manifest(dir))
      yield dir
    end
  end

  def write_invalid_config!(dir)
    config_path = File.join(dir, 'configs/example.com/bad.yml')
    FileUtils.mkdir_p(File.dirname(config_path))
    File.write(
      config_path,
      "registry:\n  id: example.com/bad\nchannel:\n  url: not-a-url\n  ttl: x\n  language: 5\n" \
      "selectors:\n  items:\n    selector: li\n"
    )
  end

  def invalid_manifest(dir)
    Html2rss::Registry::Manifest.build(
      file_index: Html2rss::Registry::Manifest.file_index(dir, ['configs/example.com/bad.yml']),
      registry_id: 'invalid',
      version: '1.0.0',
      public_key_id: TEST_KEY_ID
    )
  end
end

# Tar/gzip builders for Registry::Archive specs.
module RegistryArchiveTestSupport
  module_function

  def pack_fixture_tar_gz
    Dir.mktmpdir do |source_dir|
      configs_dir = File.join(source_dir, 'configs/example.com')
      FileUtils.mkdir_p(configs_dir)
      File.write(File.join(configs_dir, 'feed.yml'), "channel:\n  url: https://example.com\n")
      return Html2rss::Registry::Archive.pack_dir(source_dir)
    end
  end

  def pack_source_tree(io)
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'configs/a/empty'))
      File.write(File.join(dir, 'configs/a/.hidden.yml'), 'hidden')
      File.write(File.join(dir, 'configs/a/b.yml'), 'visible')
      Html2rss::Registry::Archive.pack_dir(dir, io:)
    end
  end

  def extracted_files(dir)
    Dir.glob('**/*', File::FNM_DOTMATCH, base: dir).select { |path| File.file?(File.join(dir, path)) }
  end

  def tar_gz_with_entry(name, body)
    tar_data = StringIO.new
    Gem::Package::TarWriter.new(tar_data) { |tar| tar.add_file(name, 0o644) { |io| io.write(body) } }
    gzip_tar(StringIO.new(tar_data.string))
  end

  def tar_gz_with_files(*names)
    tar_data = StringIO.new
    Gem::Package::TarWriter.new(tar_data) { |tar| names.each { |name| tar.add_file(name, 0o644) { |io| io.write('x') } } }
    gzip_tar(StringIO.new(tar_data.string))
  end

  def tar_gz_with_symlink(name, target)
    tar_data = StringIO.new
    Gem::Package::TarWriter.new(tar_data) { |tar| tar.add_symlink(name, target, 0o777) }
    gzip_tar(StringIO.new(tar_data.string))
  end

  def tar_gz_with_header(typeflag:, name:, linkname: nil, size: 0)
    header = Gem::Package::TarHeader.new(
      name:,
      mode: 0o644,
      size:,
      prefix: '',
      typeflag:,
      linkname: linkname.to_s
    ).to_s
    gzip_tar(StringIO.new(header + ("\0" * 512)))
  end

  def gzip_tar(tar_io)
    buffer = StringIO.new
    Zlib::GzipWriter.wrap(buffer) { |gz| gz.write(tar_io.string) }
    StringIO.new(buffer.string)
  end
end

RSpec.shared_context 'with copied valid bundle' do
  let(:bundle_dir) { copy_valid_bundle }

  after { FileUtils.remove_entry(bundle_dir) }
end

RSpec.shared_context 'with extraction destination' do
  let(:destination) { Dir.mktmpdir('registry-extract-') }

  after { FileUtils.remove_entry(destination) }
end

RSpec.configure do |config|
  config.include RegistryTestSupport
  config.include RegistryArchiveTestSupport
end
