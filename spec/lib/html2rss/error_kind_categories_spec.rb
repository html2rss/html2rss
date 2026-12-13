# frozen_string_literal: true

RSpec.describe Html2rss::Error, '#kind' do
  let(:categories) do
    [Html2rss::ConfigError, Html2rss::FetchError, Html2rss::BlockedError, Html2rss::NoItemsError,
     Html2rss::EnvironmentError]
  end

  let(:caller_facing) do
    ObjectSpace.each_object(Class).select do |klass|
      klass < described_class && !(klass <= Html2rss::ContractError) && !categories.include?(klass) &&
        klass.name&.start_with?('Html2rss::')
    end
  end

  it 'puts every caller-facing error under exactly one category', :aggregate_failures do
    caller_facing.each do |klass|
      expect(categories.count { |category| klass <= category }).to eq(1), "#{klass} sits under no category"
    end
  end

  {
    Html2rss::ConfigError => :config, Html2rss::FetchError => :connection, Html2rss::BlockedError => :blocked,
    Html2rss::NoItemsError => :empty, Html2rss::EnvironmentError => :environment
  }.each do |category, kind|
    it "defaults #{category} to kind #{kind.inspect}" do
      expect(category.new('x').kind).to be(kind)
    end
  end
end
