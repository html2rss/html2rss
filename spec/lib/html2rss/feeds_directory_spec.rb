# frozen_string_literal: true

require 'climate_control'
require 'tmpdir'

RSpec.describe Html2rss::FeedsDirectory do
  let(:dir) { Dir.mktmpdir('html2rss-feeds-directory') }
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
       # registry.id and channel.url must be present (directory.* is opt-in)
       configs.all? { |c| [c.dig(:registry, :id), c.dig(:channel, :url)].none? { _1.to_s.strip.empty? } }]
    end
  end

  after { FileUtils.remove_entry(dir) }

  shared_examples 'a write that waits for the lock' do |write|
    let(:manifest_after_locked_write) do
      lambda do |run|
        manifest = File.join(dir, 'manifest.json')
        File.open(File.join(dir, '.lock'), File::CREAT | File::RDWR) do |lock|
          lock.flock(File::LOCK_EX)
          pid = fork { begin run.call ensure exit!(0) end }
          sleep 0.3
          held = File.read(manifest)
          lock.flock(File::LOCK_UN)
          now = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
          deadline = now.call + 10
          sleep 0.05 until (finished = Process.wait2(pid, Process::WNOHANG)) || now.call > deadline
          Process.kill('KILL', pid) && Process.wait(pid) && raise('the forked write did not finish') unless finished

          [held, File.read(manifest)]
        end
      end
    end

    before { %w[blog keep].each { bundle.save(config, id: _1, force: true) } }

    it 'starts only after the lock is released', :aggregate_failures do
      text = JSON.parse(config.merge(registry: { id: 'imp' }, directory: { title: 'I' }).to_json).to_yaml
      before = File.read(File.join(dir, 'manifest.json'))
      held, released = manifest_after_locked_write.call(-> { write.call(bundle, config, text) })

      expect([held, released == before]).to eq([before, false])
    end
  end

  def saved_version = JSON.parse(File.read(File.join(dir, 'manifest.json')))['version'].to_i

  def read_config(id) = YAML.safe_load_file("#{dir}/configs/#{id}.yml")

  describe '#save' do
    it 'saves a feed that a registry.v1 integrity_only load accepts', :aggregate_failures do
      bundle.save(config, id: 'blog', directory: { title: 'Blog' })

      expect(bundle.save(config, directory: { title: 'N' })).to have_attributes(id: 'example.com/news')
      expect(integrity_only_ok.call).to eq([true, true, true, true])
      expect(bundle.list.map(&:id)).to eq(%w[blog example.com/news])
      expect(File.file?(File.join(dir, 'manifest.sig'))).to be(false)
    end

    it 'writes no directory unless the config or the option carries one', :aggregate_failures do
      saved = ->(id, **opts) { bundle.save(config.merge(opts.delete(:extra) || {}), id:, **opts) && read_config(id) }

      expect(saved.call('plain')).not_to have_key('directory')
      expect(saved.call('own', extra: { directory: { title: 'M' } })['directory']).to eq('title' => 'M')
      expect(saved.call('given', directory: { title: 'G' })['directory']).to eq('title' => 'G')
    end

    it 'merges the directory option over the config directory' do
      bundle.save(config.merge(directory: { title: 'M', summary: 's' }), id: 'both', directory: { title: 'G' })

      expect(read_config('both')['directory']).to eq('title' => 'G', 'summary' => 's')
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

    it 'titles an entry by channel title, directory title, then id', :aggregate_failures do
      untitled = config.merge(channel: { url: 'https://example.com/news' })

      bundle.save(untitled, id: 'other')
      bundle.save(untitled, id: 'dir', directory: { title: 'Dir Title' })

      expect(bundle.list.map(&:title)).to eq(['Dir Title', 'other'])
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

    it 'keeps the manifest version increasing when the clock does not advance', :aggregate_failures do
      allow(Time).to receive(:now).and_return(*[Time.utc(2026, 1, 2, 3, 4, 5.678r)] * 2, Time.utc(2025, 1, 1))
      versions = %w[a b c].map { |id| bundle.save(config, id:) && saved_version }

      expect(versions).to eq([20_260_102_030_405_678, 20_260_102_030_405_679, 20_260_102_030_405_680])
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

    it 'names the validation issues and fails a channel-less config with an id', :aggregate_failures do
      expect { bundle.save({}, id: 'x') }
        .to raise_error(described_class::InvalidFeedError,
                        /\AConfig does not validate: channel.url \[missing_key\] is missing; \(root\)/)
    end

    it 'raises an id error for a config with no channel url', :aggregate_failures do
      no_url = config.merge(channel: { title: 'No url' })

      expect { bundle.save(no_url) }.to raise_error(described_class::InvalidIdError)
      expect(Dir.children(dir)).to be_empty
    end

    it 'touches nothing outside its directory and keeps its lock file inside', :aggregate_failures do
      described_class.new(File.join(dir, 'b')).save(config)

      expect(Dir.children(dir)).to eq(%w[b])
      expect(Dir.children(File.join(dir, 'b'))).to contain_exactly('.lock', 'configs', 'manifest.json')
    end

    it 'keeps the listed set and the live manifest when the manifest cannot be written', :aggregate_failures do
      live = File.binread(File.join(dir, 'manifest.json')) if bundle.save(config)
      allow(Html2rss::Registry::Manifest).to receive(:build).and_raise(Errno::EIO)

      expect { bundle.save(config, force: true) }.to raise_error(described_class::StorageError)
      expect([File.binread(File.join(dir, 'manifest.json')), bundle.list.map(&:id)]).to eq([live, %w[example.com/news]])
    end

    it 'returns an entry even when the saved file vanishes before it is read', :aggregate_failures do
      allow(YAML).to receive(:safe_load_file).and_raise(Errno::ENOENT)

      expect(bundle.save(config)).to have_attributes(id: 'example.com/news', url: nil, saved_at: nil)
      expect(bundle.list.first).to have_attributes(url: nil, digest: match(/\A\h{64}\z/))
    end

    context 'with a corrupt manifest' do
      before { File.write(File.join(dir, 'manifest.json'), '{nope') }

      it 'raises the manifest error on list and save', :aggregate_failures do
        expect { bundle.list }.to raise_error(Html2rss::Registry::ManifestError)
        expect { bundle.save(config, force: true) }.to raise_error(Html2rss::Registry::ManifestError)
      end

      it 'recovers once the manifest is deleted' do
        File.delete(File.join(dir, 'manifest.json'))

        expect(bundle.save(config).id).to eq('example.com/news')
      end
    end

    it 'prunes a listed file that was deleted by hand instead of failing', :aggregate_failures do
      bundle.save(config, id: 'blog')
      File.delete(File.join(dir, 'configs/blog.yml'))
      bundle.save(config, id: 'two')

      expect(bundle.list.map(&:id)).to eq(%w[two])
      expect(integrity_only_ok.call).to eq([true, true, true, true])
    end

    it_behaves_like 'a write that waits for the lock', ->(bundle, config, _text) { bundle.save(config, id: 'late') }

    it 'keeps the saved_at of feeds a later save leaves alone', :aggregate_failures do
      bundle.save(config, id: 'blog')
      File.utime(Time.at(1_000_000), Time.at(1_000_000), File.join(dir, 'configs/blog.yml'))
      bundle.save(config, id: 'two')

      expect(bundle.list.first.saved_at).to eq(Time.at(1_000_000))
      expect(bundle.remove('blog').saved_at).to eq(Time.at(1_000_000))
    end

    it 'accepts a symbol id' do
      expect(bundle.save(config, id: :sym).id).to eq('sym')
    end

    it 'rejects a config that does not validate' do
      expect { bundle.save({ channel: { url: 'https://example.com' } }) }
        .to raise_error(described_class::InvalidFeedError)
    end

    it 'writes its temp file beside the target' do
      allow(File).to receive(:rename).and_call_original
      bundle.save(config)

      expect(File).to have_received(:rename)
        .with("#{dir}/configs/example.com/news.yml.tmp-#{Process.pid}", "#{dir}/configs/example.com/news.yml")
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

      expect { bundle.save(config.merge(strategy: :httpx), force: true) }.to raise_error(described_class::StorageError)
      expect(File.read(File.join(dir, 'configs/example.com/news.yml'))).to include('strategy: default')
      expect(Dir.glob(File.join(dir, '**/*.tmp-*'))).to be_empty
    end
  end

  describe '#import' do
    let(:texts) do
      yaml = ->(extra) { JSON.parse(config.merge(extra).to_json).to_yaml }
      { a: yaml.call(registry: { id: 'a' }, directory: { title: 'A' }),
        b: "# kept verbatim\n#{yaml.call(registry: { id: 'b/c' }, directory: { title: 'B' })}",
        no_id: yaml.call(directory: { title: 'A' }),
        alias_only: yaml.call(registry: { aliases: ['x'] }, directory: { title: 'A' }),
        neither: yaml.call({}),
        blank_dir: yaml.call(registry: { id: 'a' }, directory: { summary: 's' }),
        no_title: yaml.call(registry: { id: 'a' }),
        local: yaml.call(registry: { id: 'z' }, directory: { title: 'Z' }, strategy: 'local_file') }
    end

    it_behaves_like 'a write that waits for the lock', ->(bundle, _config, text) { bundle.import([text]) }

    it 'stores the source bytes verbatim and lists the ids', :aggregate_failures do
      expect(bundle.import([texts[:b], texts[:a]])).to eq(%w[a b/c])
      expect(File.read(File.join(dir, 'configs/b/c.yml'))).to eq(texts[:b])
      expect(bundle.list.map(&:digest)).to eq(texts.values_at(:a, :b).map { Digest::SHA256.hexdigest(_1) })
      expect(integrity_only_ok.call).to eq([true, true, true, true])
    end

    it 'refuses an existing feed unless forced', :aggregate_failures do
      bundle.import([texts[:a]])

      expect { bundle.import([texts[:a]]) }.to raise_error(described_class::IdCollisionError)
      expect(bundle.import([texts[:a]], force: true)).to eq(%w[a])
    end

    it 'rejects an id whose file is an existing directory, writing nothing', :aggregate_failures do
      FileUtils.mkdir_p(File.join(dir, 'configs/blocked.yml'))
      blocked = texts[:a].sub('id: a', 'id: blocked')

      expect { bundle.import([texts[:b], blocked], force: true) }.to raise_error(described_class::IdCollisionError)
      expect { bundle.save(config, id: 'blocked', force: true) }.to raise_error(described_class::IdCollisionError)
      expect(Dir.children(File.join(dir, 'configs'))).to eq(['blocked.yml'])
    end

    it 'rejects an id below an existing file, writing nothing', :aggregate_failures do
      FileUtils.mkdir_p(File.join(dir, 'configs'))
      File.write(File.join(dir, 'configs/x'), 'stray')

      expect { bundle.import([texts[:b], texts[:a].sub('id: a', 'id: x/y')]) }
        .to raise_error(described_class::IdCollisionError, %r{x/y})
      expect(Dir.children(File.join(dir, 'configs'))).to eq(['x'])
    end

    %i[no_id alias_only neither].each do |key|
      it "derives no id (#{key})" do
        expect { bundle.import([texts[key]]) }
          .to raise_error(described_class::InvalidFeedError, 'An imported feed needs registry.id.')
      end
    end

    it 'imports a feed without directory.* and injects none', :aggregate_failures do
      expect(bundle.import([texts[:no_title]])).to eq(['a'])
      expect(File.read(File.join(dir, 'configs/a.yml'))).to eq(texts[:no_title])
      expect(bundle.list.first).to have_attributes(id: 'a', title: 'Example News')
    end

    it 'still rejects a directory block that has no title' do
      expect { bundle.import([texts[:blank_dir]]) }
        .to raise_error(described_class::InvalidFeedError, /directory.title/)
    end

    it 'writes nothing from a mixed batch with one invalid feed', :aggregate_failures do
      expect { bundle.import([texts[:no_title], texts[:b], texts[:local]]) }
        .to raise_error(described_class::InvalidFeedError, /must fetch its url/)
      expect(Dir.children(dir)).to be_empty
    end

    {
      'a duplicate id' => [->(t) { [t[:a], t[:a]] }, /Duplicate registry.id a /],
      'unreadable YAML' => [->(t) { [t[:a], "a: [\n"] }, /readable YAML: \S/],
      'a non-mapping text' => [->(t) { [t[:a], '- x'] }, /mapping/],
      'an invalid config' => [->(t) { [t[:a], t[:local]] }, /must fetch its url/]
    }.each do |name, (build, message)|
      it "rejects #{name}, writing nothing", :aggregate_failures do
        expect { bundle.import(build.call(texts)) }.to raise_error(described_class::InvalidFeedError, message)
        expect(Dir.children(dir)).to be_empty
      end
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

    it 'reports a filesystem error without the absolute feeds directory path', :aggregate_failures do
      allow(File).to receive(:binwrite).and_raise(Errno::EACCES, "#{dir}/manifest.json")

      expect { bundle.save(config, id: 'x') }
        .to raise_error(described_class::StorageError) { |error| expect(error.message).not_to include(dir) }
    end

    it_behaves_like 'a write that waits for the lock', ->(bundle, _config, _text) { bundle.remove('blog') }

    {
      'invalid YAML' => ["a: [\n", 'not readable YAML'],
      'a non-mapping' => ["- x\n", 'not a YAML mapping'],
      'an empty file' => ['', 'not a YAML mapping']
    }.each do |name, (text, reason)|
      it "lists a feed hand-edited into #{name} as invalid and still removes it", :aggregate_failures do
        bundle.save(config, id: 'other')
        File.write(File.join(dir, 'configs/blog.yml'), text)

        expect(bundle.list.map(&:to_h)).to include(include(id: 'blog', invalid: reason), include(id: 'other'))
        expect(bundle.remove('blog')).to have_attributes(id: 'blog', invalid: reason)
        expect(bundle.list.map(&:id)).to eq(['other'])
      end
    end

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

    it 'deletes emptied host directories but never configs/' do
      bundle.save(config, id: 'example.com/sub/two')
      bundle.remove('example.com/sub/two')
      bundle.remove('blog')

      expect(Dir.children(File.join(dir, 'configs'))).to eq([])
    end

    it 'keeps a host directory that still holds a feed' do
      bundle.save(config)
      bundle.save(config, id: 'example.com/two')
      bundle.remove('example.com/two')

      expect(Dir.children(File.join(dir, 'configs/example.com'))).to eq(%w[news.yml])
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

    it 'keeps the listed set when the manifest cannot be written', :aggregate_failures do
      bundle.save(config, id: 'other')
      allow(Html2rss::Registry::Manifest).to receive(:build).and_raise(Errno::EIO)

      expect { bundle.remove('blog') }.to raise_error(described_class::StorageError)
      expect(bundle.list.map(&:id)).to eq(%w[blog other])
      expect(File.file?(File.join(dir, 'configs/blog.yml'))).to be(true)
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

    it 'titles a saved feed by its id and adds no directory when the config has none', :aggregate_failures do
      saved = Html2rss.apply(config.merge(channel: { url: 'https://example.com/news' }), save: true).saved

      expect(saved.title).to eq('example.com/news')
      expect(YAML.safe_load_file("#{dir}/configs/example.com/news.yml")).not_to have_key('directory')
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
