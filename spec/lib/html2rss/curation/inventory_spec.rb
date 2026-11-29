# frozen_string_literal: true

require 'climate_control'
require 'tmpdir'

RSpec.describe Html2rss::Curation::Inventory do
  let(:dir) { Dir.mktmpdir('html2rss-inventory') }
  let(:inventory) { described_class.new(dir) }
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
       configs.all? { Html2rss::Config.validate(_1).success? }, ids == ids.uniq]
    end
  end

  after { FileUtils.remove_entry(dir) }

  describe '.default_id' do
    {
      'https://example.com/news' => 'example.com/news',
      'https://Example.com/News/?page=2' => 'example.com/news',
      'https://example.com/' => 'example.com',
      'https://example.com/a+b/c' => 'example.com/a-b/c',
      'https://example.com/a//b+c++d/' => 'example.com/a/b-c-d',
      'https://example.com/news/-' => 'example.com/news',
      'https://example.com/aab' => 'example.com/aab',
      'not a url' => '',
      nil => ''
    }.each do |url, expected|
      it "slugs #{url.inspect} to #{expected.inspect}" do
        expect(described_class.default_id(url)).to eq(expected)
      end
    end
  end

  describe '.configured?' do
    it 'ignores an unset or blank value', :aggregate_failures do
      ClimateControl.modify(HTML2RSS_REGISTRY_DIR: nil) { expect(described_class).not_to be_configured }
      ClimateControl.modify(HTML2RSS_REGISTRY_DIR: '  ') { expect(described_class).not_to be_configured }
      ClimateControl.modify(HTML2RSS_REGISTRY_DIR: ' x ') { expect(described_class).to be_configured }
    end
  end

  describe '.from_env' do
    it 'fails with guidance when the directory is unset', :aggregate_failures do
      ClimateControl.modify(HTML2RSS_REGISTRY_DIR: nil) do
        expect(described_class).not_to be_configured
        expect { described_class.from_env }.to raise_error(described_class::NotConfiguredError, /HTML2RSS_REGISTRY_DIR/)
      end
    end

    it 'reads the directory from the environment' do
      ClimateControl.modify(HTML2RSS_REGISTRY_DIR: dir) do
        expect(described_class.from_env.save(config).id).to eq('example.com/news')
      end
    end
  end

  describe '#save' do
    it 'saves a feed that a registry.v1 integrity_only load accepts', :aggregate_failures do
      inventory.save(config, id: 'blog')

      expect(inventory.save(config)).to have_attributes(id: 'example.com/news', title: 'Example News')
      expect(integrity_only_ok.call).to eq([true, true, true])
      expect(inventory.list.map(&:id)).to eq(%w[blog example.com/news])
      expect(File.file?(File.join(dir, 'manifest.sig'))).to be(false)
    end

    it 'rejects a local-file config', :aggregate_failures do
      [config.merge(strategy: :local_file), config.merge(request: { local_file_path: '/tmp/x.html' })].each do |local|
        expect { inventory.save(local) }.to raise_error(described_class::InvalidFeedError, /must fetch its url/)
      end
    end

    it 'writes an unsigned registry.v1 manifest of the local registry', :aggregate_failures do
      inventory.save(config)

      expect(JSON.parse(File.read(File.join(dir, 'manifest.json')))).to include(
        'format' => 'registry.v1', 'registry_id' => 'local', 'public_key_id' => 'local-unsigned'
      )
    end

    it 'reports the digest the manifest lists and the file time' do
      entry = inventory.save(config)

      digest = Digest::SHA256.file(File.join(dir, 'configs/example.com/news.yml')).hexdigest

      expect(entry.to_h).to include(digest:, saved_at: match(/\A\d{4}-\d\d-\d\dT.*Z\z/))
    end

    it 'keeps a registry.id the config already carries' do
      expect(inventory.save(config.merge(registry: { id: 'mine', aliases: ['m'] })).id).to eq('mine')
    end

    it 'raises a monotonically growing version' do
      versions = Array.new(2) do |i|
        inventory.save(config, id: "f#{i}")
        JSON.parse(File.read(File.join(dir, 'manifest.json')))['version'].to_i
      end

      expect(versions.each_cons(2).all? { |a, b| b >= a }).to be(true)
    end

    it 'fails on a collision unless forced', :aggregate_failures do
      inventory.save(config)

      expect { inventory.save(config) }.to raise_error(described_class::IdCollisionError, %r{Feed example.com/news al})
      expect(inventory.save(config, force: true).id).to eq('example.com/news')
    end

    it 'rejects ids that are not a registry.id or escape configs/', :aggregate_failures do
      ['Bad Id', '../x', 'a/../b', '/abs', 'a//b', '.', ''].each do |id|
        expect { inventory.save(config, id:) }.to raise_error(described_class::InvalidIdError)
      end
      expect(Dir.children(dir)).to be_empty
    end

    it 'rejects a config that does not validate' do
      expect { inventory.save({ channel: { url: 'https://example.com' } }) }
        .to raise_error(described_class::InvalidFeedError)
    end

    it 'leaves no temp file behind', :aggregate_failures do
      inventory.save(config)

      expect(Dir.glob(File.join(dir, '**/*.tmp-*'))).to be_empty
      expect(Dir.glob(File.join(dir, '**/*')).select { File.file?(_1) }.map { File.basename(_1) })
        .to contain_exactly('news.yml', 'manifest.json')
    end

    it 'replaces a file atomically: a failed write keeps the old config', :aggregate_failures do
      inventory.save(config)
      allow(File).to receive(:rename).and_raise(Errno::EIO)

      expect { inventory.save(config.merge(strategy: :httpx), force: true) }.to raise_error(Errno::EIO)
      expect(File.read(File.join(dir, 'configs/example.com/news.yml'))).to include('strategy: default')
      expect(Dir.glob(File.join(dir, '**/*.tmp-*'))).to be_empty
    end
  end

  describe '#list' do
    it 'lists every saved feed sorted by id with its config facts', :aggregate_failures do
      inventory.save(config, id: 'zeta')
      inventory.save(config.merge(channel: { url: 'https://example.com/a', title: 'A' }), id: 'alpha')

      expect(inventory.list.map(&:id)).to eq(%w[alpha zeta])
      expect(inventory.list.first).to have_attributes(url: 'https://example.com/a', title: 'A', saved_at: be_a(Time))
    end

    it 'lists nothing for an empty directory' do
      expect(inventory.list).to eq([])
    end
  end

  describe '#remove' do
    before { inventory.save(config, id: 'blog') }

    it 'returns the removed entry and deletes only its file', :aggregate_failures do
      saved = inventory.save(config)

      expect(inventory.remove('example.com/news')).to eq(saved)
      expect(File.exist?(File.join(dir, 'configs/example.com/news.yml'))).to be(false)
      expect(File.exist?(File.join(dir, 'configs/blog.yml'))).to be(true)
    end

    it 'rewrites the manifest without the feed', :aggregate_failures do
      inventory.save(config)
      inventory.remove('example.com/news')

      expect(JSON.parse(File.read(File.join(dir, 'manifest.json')))['files'].keys).to eq(%w[configs/blog.yml])
      expect(integrity_only_ok.call).to eq([true, true, true])
    end

    it 'leaves no manifest once the last feed is removed' do
      inventory.remove('blog')

      expect(File.exist?(File.join(dir, 'manifest.json'))).to be(false)
    end

    it 'fails to remove an unknown id' do
      expect { inventory.remove('nope') }.to raise_error(described_class::UnknownIdError, /nope/)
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
      expect(integrity_only_ok.call).to eq([true, true, true])
      expect(Html2rss.remove('example.com/news').id).to eq('example.com/news')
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
        expect { Html2rss.apply(config, save: true) }.to raise_error(described_class::NotConfiguredError)
        expect(Html2rss::RequestService).not_to have_received(:execute)
      end
    end
  end
end
