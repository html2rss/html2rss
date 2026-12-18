# frozen_string_literal: true

require 'spec_helper'
require 'tempfile'

RSpec.describe Html2rss::RequestService::LocalFileStrategy do
  subject(:execute) { described_class.new(ctx).execute }

  let(:file_path) { temp_file.path }
  let(:budget) do
    instance_double(
      Html2rss::RequestService::Budget,
      consume!: nil,
      remaining_timeout_seconds: 30.0,
      effective_timeout_seconds: 30.0,
      elapsed_seconds: 0.0
    )
  end
  let(:temp_file) do
    Tempfile.new(%w[test .html]).tap do |f|
      f.write('<html><body><h1>Hello World</h1></body></html>')
      f.close
    end
  end

  after do
    temp_file.unlink
  end

  context 'with a valid file path' do
    let(:policy) do
      instance_double(
        Html2rss::RequestService::Policy,
        validate_request!: nil,
        max_decompressed_bytes_for: 1_000_000,
        total_timeout_seconds: 30
      )
    end
    let(:ctx) do
      Html2rss::RequestService::Context.new(
        url: 'https://example.com',
        request: { local_file_path: file_path },
        policy:,
        budget:
      )
    end

    it 'reads the file content and returns a Response object', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      response = execute
      expect(response.body).to eq('<html><body><h1>Hello World</h1></body></html>')
      expect(response.status).to eq(200)
      expect(response.headers).not_to have_key('content-type')
      expect(response).to be_html_response
      expect(response.url.to_s).to eq('https://example.com/')
    end

    it 'reads the file as UTF-8 whatever the process locale' do
      allow(File).to receive(:read).and_call_original
      execute

      expect(File).to have_received(:read).with(file_path, encoding: Encoding::UTF_8)
    end

    it 'lets a meta declaration decide the encoding, as a browser opening the file would' do
      File.binwrite(file_path, "<!DOCTYPE html><meta charset=windows-1252><h1>Caff\xE8</h1>".b)

      expect(execute.parsed_body.at_css('h1').text).to eq('Caffè')
    end

    it 'skips remote budget and policy preflight for CLI --input', :aggregate_failures do
      allow(Html2rss::RequestService::BlockedSurface).to receive(:interstitial_signature_for).and_call_original

      execute

      expect(budget).not_to have_received(:consume!)
      expect(policy).not_to have_received(:validate_request!)
      expect(Html2rss::RequestService::BlockedSurface).not_to have_received(:interstitial_signature_for)
    end
  end

  context 'with a missing file path' do
    let(:ctx) do
      Html2rss::RequestService::Context.new(
        url: 'https://example.com',
        request: { local_file_path: '/nonexistent/file.html' },
        budget:
      )
    end

    it 'raises Errno::ENOENT' do
      expect { execute }.to raise_error(Errno::ENOENT)
    end
  end

  context 'without local_file_path in request context' do
    let(:ctx) do
      Html2rss::RequestService::Context.new(
        url: 'https://example.com',
        request: {},
        budget:
      )
    end

    it 'raises InvalidOption' do
      expect { execute }.to raise_error(Html2rss::InvalidOption, /Local file path is required/)
    end
  end
end
