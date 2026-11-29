# frozen_string_literal: true

require 'climate_control'
require 'tmpdir'

RSpec.describe Html2rss::Registry::LocalBundle do
  let(:dir) { Dir.mktmpdir('html2rss-local-bundle') }
  let(:bundle) { described_class.new(dir) }
  let(:config) do
    {
      channel: { url: 'https://example.com/news', title: 'Example News' },
      strategy: :default,
      selectors: { items: { selector: 'article', enhance: false }, title: { selector: 'h1' },
                   url: { selector: 'a', extractor: 'href' } }
    }
  end
  # Mirrors what a registry.v1 loader in :integrity_only mode checks: manifest parses, every listed file
  # exists with the listed digest, every config validates, registry.id is unique.
  let(:integrity_only_ok) do
    lambda do
      manifest = Html2rss::Registry::Manifest.parse(File.read(File.join(dir, 'manifest.json')))
      paths = manifest.files.keys.to_h { |path| [path, Html2rss::Registry::BundleRelativePath.resolve_config!(dir, path)] }
      configs = paths.values.map { YAML.safe_load_file(_1, symbolize_names: true) }
      ids = configs.map { _1.dig(:registry, :id) }
      [paths.map { |path, file| Digest::SHA256.file(file).hexdigest == manifest.files.fetch(path) }.all?,
       configs.all? { Html2rss::Config.validate(_1).success? }, ids == ids.uniq,
       # CatalogBuilder.assemble_entry: directory.title, registry.id and channel.url must be present
       configs.all? do |c|
         c.values_at(:directory, :registry, :channel).zip(%i[title id url]).none? do |h, k|
           h&.dig(k).to_s.strip.empty?
         end
       end]
    end
  end

  after { FileUtils.remove_entry(dir) }

  describe '#save' do
    it 'saves a feed that a registry.v1 integrity_only load accepts', :aggregate_failures do
      bundle.save(config, id: 'blog')

      expect(bundle.save(config)).to have_attributes(id: 'example.com/news', title: 'Example News')
      expect(integrity_only_ok.call).to eq([true, true, true, true])
      expect(bundle.list.map(&:id)).to eq(%w[blog example.com/news])
      expect(File.file?(File.join(dir, 'manifest.sig'))).to be(false)
    end

    {
      'the channel title' => [{}, 'Example News'],
      'the config directory title' => [{ directory: { title: 'Mine' } }, 'Mine'],
      'the id without a channel title' => [{ channel: { url: 'https://example.com/x' } }, 'f']
    }.each do |source, (override, expected)|
      it "writes directory.title from #{source}" do
        bundle.save(config.merge(override), id: 'f')

        expect(YAML.safe_load_file("#{dir}/configs/f.yml").dig('directory', 'title')).to eq(expected)
      end
    end

    it 'rejects a local-file config', :aggregate_failures do
      [config.merge(strategy: :local_file), config.merge(request: { local_file_path: '/tmp/x.html' })].each do |local|
        expect { bundle.save(local) }.to raise_error(described_class::InvalidFeedError, /must fetch its url/)
      end
    end

    it 'writes an unsigned registry.v1 manifest of the local registry', :aggregate_failures do
      bundle.save(config)

      expect(JSON.parse(File.read(File.join(dir, 'manifest.json')))).to include(
        'format' => 'registry.v1', 'registry_id' => 'local', 'public_key_id' => 'local'
      )
    end

    it 'reports the digest the manifest lists and the file time' do
      entry = bundle.save(config)

      digest = Digest::SHA256.file(File.join(dir, 'configs/example.com/news.yml')).hexdigest

      expect(entry.to_h).to include(digest:, saved_at: match(/\A\d{4}-\d\d-\d\dT.*Z\z/))
    end

    it 'keeps a registry.id and aliases the config already carries', :aggregate_failures do
      expect(bundle.save(config.merge(registry: { id: 'mine', aliases: ['m'] })).id).to eq('mine')
      expect(YAML.safe_load_file("#{dir}/configs/mine.yml")['registry']).to eq('id' => 'mine', 'aliases' => ['m'])
    end

    it 'stamps a sortable UTC millisecond version', :aggregate_failures do
      allow(Time).to receive(:now).and_return(Time.new(2026, 1, 2, 4, 4, 5.678r, '+01:00'))
      bundle.save(config)

      expect(JSON.parse(File.read(File.join(dir, 'manifest.json')))['version']).to eq('20260102030405678')
    end

    it 'fails on a collision unless forced', :aggregate_failures do
      bundle.save(config)

      expect { bundle.save(config) }.to raise_error(described_class::IdCollisionError, %r{Feed example.com/news al})
      expect(bundle.save(config, force: true).id).to eq('example.com/news')
    end

    it 'rejects ids that are not a registry.id or escape configs/', :aggregate_failures do
      ['Bad Id', '../x', 'a/../b', '/abs', 'a//b', '.', ''].each do |id|
        expect { bundle.save(config, id:) }.to raise_error(described_class::InvalidIdError)
      end

      expect(Dir.children(dir)).to be_empty
    end

    it 'names the rejected id in the error', :aggregate_failures do
      expect { bundle.save(config, id: 'Bad Id') }
        .to raise_error(described_class::InvalidIdError, /"Bad Id" must match .*dot-only path segment/)
    end

    it 'raises an id error for a config with neither id nor channel' do
      expect { bundle.save({}) }.to raise_error(described_class::InvalidIdError)
    end

    it 'saves a config whose request is not a local file' do
      expect(bundle.save(config.merge(request: { max_redirects: 3 }), id: 'r').id).to eq('r')
    end

    it 'fails on a listed id whose file was deleted by hand' do
      bundle.save(config, id: 'blog')
      File.delete(File.join(dir, 'configs/blog.yml'))

      expect { bundle.save(config, id: 'blog') }.to raise_error(described_class::IdCollisionError)
    end

    it 'fails on an unlisted file already on disk' do
      FileUtils.mkdir_p(File.join(dir, 'configs'))
      File.write(File.join(dir, 'configs/blog.yml'), 'x')

      expect { bundle.save(config, id: 'blog') }.to raise_error(described_class::IdCollisionError)
    end

    it 'lists manifest files sorted by path' do
      %w[b a c].each { bundle.save(config, id: _1) }

      expect(JSON.parse(File.read(File.join(dir,
                                            'manifest.json')))['files'].keys).to eq(%w[configs/a.yml configs/b.yml
                                                                                       configs/c.yml])
    end

    it 'writes temp files inside the bundle directory' do
      allow(File).to receive(:write).and_call_original
      bundle.save(config, id: 'blog')

      expect(File).to have_received(:write).with(match(/\A#{dir}.*\.tmp-#{Process.pid}\z/), anything).twice
    end

    it 'names the validation issues and fails a channel-less config with an id', :aggregate_failures do
      expect { bundle.save({}, id: 'x') }
        .to raise_error(described_class::InvalidFeedError,
                        /\AConfig does not validate: channel.url \[missing_key\] is missing; \(root\)/)
    end

    it 'propagates a failure before any temp file exists' do
      allow(FileUtils).to receive(:mkdir_p).and_raise(Errno::EACCES)

      expect { bundle.save(config) }.to raise_error(Errno::EACCES)
    end

    it 'accepts a symbol id' do
      expect(bundle.save(config, id: :sym).id).to eq('sym')
    end

    it 'rejects a config that does not validate' do
      expect { bundle.save({ channel: { url: 'https://example.com' } }) }
        .to raise_error(described_class::InvalidFeedError)
    end

    it 'leaves no temp file behind', :aggregate_failures do
      bundle.save(config)

      expect(Dir.glob(File.join(dir, '**/*.tmp-*'))).to be_empty
      expect(Dir.glob(File.join(dir, '**/*')).select { File.file?(_1) }.map { File.basename(_1) })
        .to contain_exactly('news.yml', 'manifest.json')
    end

    it 'replaces a file atomically: a failed write keeps the old config', :aggregate_failures do
      bundle.save(config)
      allow(File).to receive(:rename).and_raise(Errno::EIO)

      expect { bundle.save(config.merge(strategy: :httpx), force: true) }.to raise_error(Errno::EIO)
      expect(File.read(File.join(dir, 'configs/example.com/news.yml'))).to include('strategy: default')
      expect(Dir.glob(File.join(dir, '**/*.tmp-*'))).to be_empty
    end
  end

  describe '#list' do
    it 'lists every saved feed sorted by id with its config facts', :aggregate_failures do
      bundle.save(config, id: 'a-b')
      bundle.save(config.merge(channel: { url: 'https://example.com/a', title: 'A' }), id: 'a')

      expect(bundle.list.map(&:id)).to eq(%w[a a-b])
      expect(bundle.list.first).to have_attributes(url: 'https://example.com/a', title: 'A', saved_at: be_a(Time))
    end

    it 'lists nothing for an empty directory' do
      expect(bundle.list).to eq([])
    end
  end

  describe '#remove' do
    before { bundle.save(config, id: 'blog') }

    it 'lists and removes a feed whose file was deleted by hand', :aggregate_failures do
      File.delete(File.join(dir, 'configs/blog.yml'))

      expect(bundle.list).to match([have_attributes(id: 'blog', url: nil, title: nil, saved_at: nil)])
      expect(bundle.remove('blog')).to have_attributes(id: 'blog', url: nil)
      expect(File.exist?(File.join(dir, 'manifest.json'))).to be(false)
    end

    it 'returns the removed entry and deletes only its file', :aggregate_failures do
      saved = bundle.save(config)

      expect(bundle.remove('example.com/news')).to eq(saved)
      expect(File.exist?(File.join(dir, 'configs/example.com/news.yml'))).to be(false)
      expect(File.exist?(File.join(dir, 'configs/blog.yml'))).to be(true)
    end

    it 'rewrites the manifest without the feed', :aggregate_failures do
      bundle.save(config)
      bundle.remove('example.com/news')

      expect(JSON.parse(File.read(File.join(dir, 'manifest.json')))['files'].keys).to eq(%w[configs/blog.yml])
      expect(integrity_only_ok.call).to eq([true, true, true, true])
    end

    it 'leaves no manifest once the last feed is removed' do
      bundle.remove('blog')

      expect(File.exist?(File.join(dir, 'manifest.json'))).to be(false)
    end

    it 'rejects removing an id that is not a registry.id' do
      expect { bundle.remove('../x') }.to raise_error(described_class::InvalidIdError)
    end

    it 'fails to remove an unknown id' do
      expect { bundle.remove('nope') }.to raise_error(described_class::UnknownIdError, /nope/)
    end
  end

  describe 'with Html2rss.apply' do
    let(:response) do
      Html2rss::RequestService::Response.new(
        body: '<html><body><article><a href="/n/item"><h1>item</h1></a></article></body></html>',
        url: Html2rss::Url.from_absolute('https://example.com/news'),
        headers: { 'content-type' => 'text/html' }, status: 200
      )
    end

    before { allow(Html2rss::RequestService).to receive(:execute) { |ctx, **| ctx.budget.consume! && response } }

    around { |example| ClimateControl.modify(HTML2RSS_REGISTRY_DIR: dir, &example) }

    it 'saves on apply, lists, and removes through the facade', :aggregate_failures do
      result = Html2rss.apply(config, save: true)

      expect(result.saved.id).to eq('example.com/news')
      expect(Html2rss.feeds.map(&:id)).to eq(['example.com/news'])
      expect(integrity_only_ok.call).to eq([true, true, true, true])
      expect(Html2rss.remove('example.com/news').id).to eq('example.com/news')
    end

    it 'rejects id or force without save', :aggregate_failures do
      expect { Html2rss.apply(config, id: 'x') }.to raise_error(Html2rss::InvalidOption, /need save/)
      expect { Html2rss.apply(config, force: true) }.to raise_error(Html2rss::InvalidOption, /need save/)
    end

    it 'does not save without save: true' do
      expect(Html2rss.apply(config).saved).to be_nil
    end

    it 'does not save an empty feed', :aggregate_failures do
      empty = config.merge(selectors: config[:selectors].merge(items: { selector: 'aside', enhance: false }))

      expect(Html2rss.apply(empty, save: true).saved).to be_nil
      expect(Html2rss.feeds).to eq([])
    end

    it 'fails before fetching when the directory is unset', :aggregate_failures do
      ClimateControl.modify(HTML2RSS_REGISTRY_DIR: nil) do
        expect { Html2rss.apply(config, save: true) }.to raise_error(Html2rss::Curation::LocalFeeds::NotConfiguredError)
        expect(Html2rss::RequestService).not_to have_received(:execute)
      end
    end
  end
end
