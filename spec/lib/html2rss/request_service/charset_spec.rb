# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Html2rss::RequestService::Charset do
  describe '.decode' do
    context 'with a windows-1258 page' do
      let(:bytes) { File.binread('spec/fixtures/windows_1258_vietnamese.html') }
      let(:expected) { "<!doctype html><title>x</title><h1>Ti\u00EA\u0301ng Vi\u00EA\u0323t \u0110\u0103 \u20AC</h1>" }

      it 'decodes Vietnamese text through the WHATWG index (combining marks, no NFC)' do
        expect(described_class.decode(bytes, 'windows-1258')).to eq(expected)
      end

      it 'decodes it from a meta declaration too' do
        html = '<meta charset="windows-1258">'
        expect(described_class.decode("#{html}\xEA\xEC".b)).to eq("#{html}\u00EA\u0301")
      end
    end

    {
      'UTF-8' => ["\xEF\xBB\xBFCaff\xC3\xA8".b, 'Caffè'],
      'UTF-16BE' => ["\xFE\xFF\x00C\x00\xE8".b, 'Cè'],
      'UTF-16LE' => ["\xFF\xFEC\x00\xE8\x00".b, 'Cè']
    }.each do |name, (bytes, text)|
      it "strips a #{name} byte order mark and lets it override the Content-Type label" do
        expect(described_class.decode(bytes, 'windows-1252')).to eq(text)
      end
    end

    it 'lets a byte order mark override a meta declaration' do
      expect(described_class.decode("\xEF\xBB\xBF<meta charset=koi8-r>\xC3\xA8".b)).to eq('<meta charset=koi8-r>è')
    end

    it 'prefers a known Content-Type label over the meta declaration' do
      expect(described_class.decode("<meta charset=koi8-r>\xE8".b, ' Latin1 ')).to eq('<meta charset=koi8-r>è')
    end

    it 'falls through an unknown Content-Type label to the meta declaration' do
      expect(described_class.decode("<meta charset=latin1>\xE8".b, 'x-nonsense')).to eq('<meta charset=latin1>è')
    end

    it 'decodes as UTF-8 with replacement when nothing declares an encoding' do
      expect(described_class.decode("Caff\xC3\xA8 \xFF".b)).to eq('Caffè �')
    end

    it 'reads a body tagged with any encoding as bytes' do
      expect(described_class.decode("\xE8".dup.force_encoding(Encoding::UTF_8), 'latin1')).to eq('è')
    end

    it 'decodes every windows-1252 byte, the five undefined ones as C1 controls' do
      bytes = (0x80..0xFF).to_a.pack('C*')

      expect(described_class.decode(bytes, 'windows-1252')).to eq(bytes.force_encoding(Encoding::Windows_1252)
        .encode(Encoding::UTF_8, fallback: ->(char) { char.ord.chr(Encoding::UTF_8) }))
    end

    it 'decodes a byte undefined in a windows table and its WHATWG index as one U+FFFD, keeping the page' do
      expect(described_class.decode("a\xAA\xE1".b, 'windows-1253')).to eq("a\xEF\xBF\xBD\xCE\xB1".dup.force_encoding(Encoding::UTF_8))
    end

    it 'keeps multibyte fallback chains strict: no C1 mapping outside windows tables' do
      expect(described_class.decode("\xD6\xD0\x80".b, 'gb2312')).to eq("\xE4\xB8\xAD\xE2\x82\xAC".dup.force_encoding(Encoding::UTF_8))
    end

    it 'decodes a big5-hkscs label with Big5-HKSCS alone' do
      expect(described_class.decode("\xC6\xA1".b, 'big5-hkscs')).to eq('①')
    end

    it 'normalizes the Content-Type label before choosing its Ruby encodings' do
      expect(described_class.decode("\xC6\xA1".b, ' Big5-HKSCS ')).to eq('①')
    end

    it 'decodes an empty body under a replacement label to an empty string' do
      expect(described_class.decode(''.b, 'replacement')).to eq('')
    end

    it 'decodes a non-empty body under a replacement label to a single U+FFFD' do
      expect(described_class.decode('abc'.b, 'hz-gb-2312')).to eq("\uFFFD")
    end

    it 'decodes x-user-defined from the Content-Type label' do
      expect(described_class.decode("A\x7F\x80\xFF".b, 'x-user-defined')).to eq("A\x7F#{[0xF780, 0xF7FF].pack('U*')}")
    end

    it 'decodes every byte under every WHATWG label to valid UTF-8', :aggregate_failures do
      bytes = (0..0xFF).to_a.pack('C*')

      described_class::Labels::ALL.each_key do |label|
        expect(described_class.decode(bytes, label)).to be_valid_encoding
      end
    end
  end

  describe '.decode recovery' do
    let(:recovery) { described_class::Recovery }
    let(:japanese) { "\u65E5\u672C\u8A9E\u306E\u30C6\u30B9\u30C8\u3067\u3059\u3002" * 60 }
    let(:page) { "<html><body><p>#{japanese}</p></body></html>" }
    let(:spanish) { "<p>#{spanish_unit * 20}</p>" }
    let(:czech) { "<meta charset=\"windows-1250\"><p>#{czech_unit * 30}</p>" }

    def spanish_unit = "Firma en el Libro: se\u00F1or Garc\u00EDa, canci\u00F3n y ma\u00F1ana. "
    def czech_unit = "P\u0159\u00EDli\u0161 \u017Elu\u0165ou\u010Dk\u00FD. "

    before { allow(recovery).to receive(:best_label).and_call_original }

    it 'keeps the Japanese text of a labelled EUC-JP page that has a few invalid bytes', :aggregate_failures do
      bytes = page.encode('EUC-JP').b
      [40, 200, 400].each { |index| bytes[index] = "\xFF".b }
      decoded = described_class.decode(bytes, 'euc-jp')

      expect(decoded).to include(japanese[0, 27])
      expect(decoded.count("\uFFFD")).to be <= 6
    end

    it 'decodes an undeclared Shift_JIS page as Shift_JIS' do
      expect(described_class.decode(page.encode('Shift_JIS').b)).to eq(page)
    end

    it 'never reads an undeclared EUC-JP page as half-width katakana, abstaining is fine' do
      bytes = page.encode('EUC-JP').b

      expect([page, bytes.dup.force_encoding(Encoding::UTF_8).scrub]).to include(described_class.decode(bytes))
    end

    it 'decodes an undeclared latin-1 page as windows-1252' do
      expect(described_class.decode(spanish.encode('ISO-8859-1').b)).to eq(spanish)
    end

    it 'decodes cp1250 bytes under a UTF-8 header and a windows-1250 meta as windows-1250' do
      expect(described_class.decode(czech.encode('Windows-1250').b, 'utf-8')).to eq(czech)
    end

    it 'keeps a valid UTF-8 page without a second attempt', :aggregate_failures do
      expect(described_class.decode(page.b, 'utf-8')).to eq(page)
      expect(recovery).not_to have_received(:best_label)
    end

    it 'keeps healthy legacy pages unchanged without a second attempt', :aggregate_failures do
      { 'euc-jp' => page, 'shift_jis' => page, 'windows-1252' => spanish }.each do |label, text|
        expect(described_class.decode(text.encode(label).b, label)).to eq(text)
      end
      expect(recovery).not_to have_received(:best_label)
    end

    it 'keeps a UTF-8 body under a legacy label that fails its strict decode' do
      expect(described_class.decode("<p>#{japanese}</p>".b, 'euc-jp')).to eq("<p>#{japanese}</p>")
    end

    it 'keeps a long labelled EUC-JP page with a few invalid bytes without a second attempt', :aggregate_failures do
      bytes = (page.encode('EUC-JP').b * 12)
      [40, 5000, 9000].each { |index| bytes[index] = "\xFF".b }

      expect(described_class.decode(bytes, 'euc-jp')).to include(japanese[0, 27])
      expect(recovery).not_to have_received(:best_label)
    end

    it 'does not re-check a body too short to judge', :aggregate_failures do
      bytes = "caf\xE9 \xE9 \xE9 \xE9".b

      expect(described_class.decode(bytes)).to eq("caf\uFFFD \uFFFD \uFFFD \uFFFD")
      expect(recovery).not_to have_received(:best_label)
    end

    it 'keeps a UTF-8 page with one stray byte without a second attempt', :aggregate_failures do
      bytes = "#{spanish}\xFF".b

      expect(described_class.decode(bytes, 'utf-8')).to eq("#{spanish}\uFFFD")
      expect(recovery).not_to have_received(:best_label)
    end

    it 'falls back to UTF-8 scrubbed when a legacy decode is mostly replacement characters' do
      bytes = Random.new(3).bytes(4000)

      expect(described_class.decode(bytes, 'gbk')).to eq(bytes.dup.force_encoding(Encoding::UTF_8).scrub)
    end

    it 'scrubs a UTF-16 or ISO-2022 labelled body that fails its strict decode', :aggregate_failures do
      bytes = "<p>caf\xC3\xA8 \xFF</p>x".b

      expect(described_class.decode(bytes, 'utf-16le')).to eq("<p>caf\u00E8 \uFFFD</p>x")
      expect(described_class.decode(bytes, 'iso-2022-jp')).to eq("<p>caf\u00E8 \uFFFD</p>x")
    end

    it 'takes the meta label from the first byte of the body' do
      text = "<meta charset=windows-1250>#{czech.sub(/\A<meta[^>]*>/, '')}"

      expect(described_class.decode(text.encode('Windows-1250').b, 'utf-8')).to eq(text)
    end

    it 'recovers an undeclared latin-1 page whose accents are rare', :aggregate_failures do
      text = "<p>#{'Firma en el libro de visitas, gracias por todo. ' * 120}se\u00F1or Garc\u00EDa canci\u00F3n</p>"

      expect(described_class.decode(text.encode('ISO-8859-1').b)).to eq(text)
      expect(recovery).to have_received(:best_label)
    end

    it 'keeps a UTF-8 page with a few stray bytes as UTF-8, not as windows-1252', :aggregate_failures do
      bytes = "#{page}\xFF\xFE\xFD\xFC".b

      expect(described_class.decode(bytes, 'utf-8')).to eq("#{page}\uFFFD\uFFFD\uFFFD\uFFFD")
      expect(recovery).to have_received(:best_label)
    end

    it 'scrubs a large UTF-16 or ISO-2022 labelled body that fails its strict decode', :aggregate_failures do
      bytes = "#{"<p>caf\xC3\xA8 \xFF</p>".b * 40}x".b
      expected = "#{"<p>caf\u00E8 \uFFFD</p>" * 40}x"

      expect(described_class.decode(bytes, 'utf-16le')).to eq(expected)
      expect(described_class.decode(bytes, 'iso-2022-jp')).to eq(expected)
    end

    [[255, false], [256, true]].each do |size, checked|
      it "re-checks a UTF-8 decode of #{size} characters with stray bytes: #{checked}" do
        described_class.decode("#{'a' * (size - 3)}\xFF\xFF\xFF".b, 'utf-8')

        expect(recovery).to have_received(:best_label).exactly(checked ? 1 : 0).times
      end
    end

    it 'keeps a legacy decode with exactly one U+FFFD in twenty characters' do
      expect(described_class.decode("\xD6\xD0#{'a' * 18}\xFF".b, 'gbk')).to eq("\u4E2D#{'a' * 18}\uFFFD")
    end

    it 'decides on the whole body: a head that suits windows-1252 does not turn a UTF-8 tail into mojibake' do
      bytes = ("\xE9".b * 20) + ('a' * 66_000).b + page.b
      expected = ("\uFFFD" * 20) + ('a' * 66_000) + page

      expect(described_class.decode(bytes, 'utf-8')).to eq(expected)
    end

    {
      'Big5' => "\u7E41\u9AD4\u4E2D\u6587\u7DB2\u9801\u5167\u5BB9\u8207\u65B0\u805E\u5831\u5C0E",
      'GBK' => "\u7B80\u4F53\u4E2D\u6587\u7F51\u9875\u5185\u5BB9\u4E0E\u65B0\u95FB\u62A5\u9053",
      'EUC-KR' => "\uD55C\uAD6D\uC5B4\uC6F9\uD398\uC774\uC9C0\uC640\uB274\uC2A4\uBCF4\uB3C4"
    }.each do |name, unit|
      it "never reads undeclared #{name} text as another CJK charset's text" do
        text = "<p>#{unit * 40}</p>"
        bytes = text.encode(name).b

        expect([text, bytes.dup.force_encoding(Encoding::UTF_8).scrub]).to include(described_class.decode(bytes))
      end
    end

    it 'accepts a candidate with exactly half the declared mess and rejects one with more', :aggregate_failures do
      declared = "#{'a' * 400}#{"\uFFFD" * 4}"

      expect(recovery.accept?("#{'a' * 400}\uFFFD\uFFFD", 'utf-8', declared, 'utf-8')).to be(true)
      expect(recovery.accept?("#{'a' * 400}\uFFFD\uFFFD\uFFFD", 'utf-8', declared, 'utf-8')).to be(false)
    end

    it 'accepts at most one mess per DECENT characters', :aggregate_failures do
      declared = "\uFFFD" * 10

      expect(recovery.accept?("#{'a' * 99}\uFFFD", 'utf-8', declared, 'utf-8')).to be(true)
      expect(recovery.accept?("#{'a' * 98}\uFFFD", 'utf-8', declared, 'utf-8')).to be(false)
    end

    it 'calls a decode Japanese from one kana in ten CJK characters', :aggregate_failures do
      expect(recovery.send(:kana?, "\u3042#{"\u65E5" * 9}")).to be(true)
      expect(recovery.send(:kana?, "\u3042#{"\u65E5" * 10}")).to be(false)
    end

    it 'does not call a decode Japanese without kana', :aggregate_failures do
      expect(recovery.send(:kana?, "\u65E5" * 20)).to be(false)
      expect(recovery.send(:kana?, 'abc')).to be(false)
    end

    it 'takes the only accepted CJK candidate and abstains between several', :aggregate_failures do
      plain = 'a' * 30

      expect(recovery.send(:choose, [['big5', plain]])).to eq(['big5', plain])
      expect(recovery.send(:choose, [['big5', plain], ['gbk', plain]])).to be_nil
      expect(recovery.send(:choose, [])).to be_nil
    end

    it 'prefers a kana-heavy Japanese candidate over GBK, and a non-CJK candidate with less mess',
       :aggregate_failures do
      kana = "\u3042\u65E5"

      expect(recovery.send(:choose, [['gbk', 'a' * 30], ['shift_jis', kana]])).to eq(['shift_jis', kana])
      expect(recovery.send(:choose, [['gbk', "a\uFFFD"], ['windows-1252', 'a' * 30]])).to eq(['windows-1252', 'a' * 30])
    end

    it 'cuts the last four characters of a probe only when the body is longer than the probe', :aggregate_failures do
      limit = 64 * 1024

      expect(recovery.send(:probe, 'abcdefghij', 'x' * limit)).to eq('abcdefghij')
      expect(recovery.send(:probe, 'abcdefghij', 'x' * (limit + 1))).to eq('abcdef')
    end

    it 'counts runs of non-ASCII characters as mess for windows-1252 only', :aggregate_failures do
      text = "\u00E3\u0081\u0082"

      expect(recovery.send(:mess, text, 'windows-1252')).to eq(3)
      expect(recovery.send(:mess, text, 'utf-8')).to eq(0)
    end

    it 'counts CJK between ASCII letters and half-width katakana as mess', :aggregate_failures do
      expect(recovery.send(:mess, "a\u65E5b", 'utf-8')).to eq(1)
      expect(recovery.send(:mess, "\uFF71 \u65E5", 'utf-8')).to eq(1)
    end

    it 'rejects a windows-1252 candidate whose non-ASCII runs outweigh the declared mess' do
      declared = "#{'a' * 300}#{"\uFFFD" * 10}"
      latin = "\u00E3\u0081" * 200

      expect(recovery.best_label('<p>'.b, 'utf-8') { |label, _| label == 'windows-1252' ? latin : declared })
        .to eq('utf-8')
    end

    it 'ranks accepted candidates by their mess including windows-1252 runs' do
      pairs = [['windows-1252', "\u00E3\u0081"], ['gbk', 'a']]

      expect(recovery.send(:choose, pairs)).to eq(%w[gbk a])
    end

    it 'falls back to the declared decode when a probe-accepted candidate fails on the whole body' do
      allow(recovery).to receive(:best_label).and_return('windows-1252')

      expect(described_class.decode("#{page}\xFF\xFE\xFD\xFC".b, 'utf-8')).to eq("#{page}\uFFFD\uFFFD\uFFFD\uFFFD")
    end

    it 'takes a candidate that also holds on the whole body' do
      allow(recovery).to receive(:best_label).and_return('shift_jis')

      expect(described_class.decode(page.encode('Shift_JIS').b, 'utf-8')).to eq(page)
    end

    it 'returns the declared label when no candidate is accepted, else the winner', :aggregate_failures do
      messy = "#{'a' * 300}#{"\uFFFD" * 10}"
      body = '<p>x</p>'.b

      expect(recovery.best_label(body, 'utf-8') { |_label, _sample| messy }).to eq('utf-8')
      expect(recovery.best_label(body, 'utf-8') { |label, _| label == 'windows-1252' ? 'a' * 300 : messy })
        .to eq('windows-1252')
    end

    it 'scores a meta label and its guess once, so one accepted CJK candidate is taken' do
      body = '<meta charset=x-gbk>'.b
      winner = recovery.best_label(body, 'utf-8') { |label, _| label.include?('gbk') ? 'a' * 300 : "a#{"\uFFFD" * 10}" }

      expect(winner).to include('gbk')
    end

    it 'ignores a replacement or windows-1258 meta label as a candidate', :aggregate_failures do
      %w[hz-gb-2312 windows-1258].each do |meta|
        bytes = "<meta charset=#{meta}>#{"\xFFa" * 300}".b

        expect(described_class.decode(bytes, 'utf-8')).to be_valid_encoding
      end
    end

    it 'rechecks a large UTF-16 labelled body at the UTF-8 rate, not the legacy one' do
      described_class.decode("#{'a' * 1000}\xFF".b * 3, 'utf-16le')

      expect(recovery).to have_received(:best_label)
    end

    {
      'casual' => "\u314B\u314B\u314B \uC624\uB298 \uC9C4\uC9DC \uC6C3\uACBC\uB2E4 \u314E\u314E \u3160\u3160 ",
      'physics (Greek letters)' => "\uBB3C\uB9AC\uD559 \u03B1 \u03B2 \u03B3 \u0394 \u03A9 \uC5D0\uB108\uC9C0 ",
      'outline (Roman numerals)' => "\u2160. \u2161. \u2162. \uAC1C\uC694 \uBAA9\uCC28 \u314B\u314B ",
      'formal' => "\uD55C\uAD6D\uC5B4 \uBB38\uC11C\uB294 \uACF5\uC2DD\uC801\uC778 \uBB38\uCCB4\uB85C. "
    }.each do |kind, unit|
      it "does not read undeclared #{kind} EUC-KR Korean as Japanese" do
        text = "<p>#{unit * 40}</p>"
        bytes = text.encode('EUC-KR').b

        expect([text, bytes.dup.force_encoding(Encoding::UTF_8).scrub]).to include(described_class.decode(bytes))
      end
    end

    it 'never reads undeclared EUC-JP Japanese as Korean or other text, abstaining is fine' do
      text = "<p>#{"\u30C6\u30B9\u30C8\u3067\u3059\u3002\u65E5\u672C\u8A9E\u306E\u30DA\u30FC\u30B8 " * 60}</p>"
      bytes = text.encode('EUC-JP').b

      expect([text, bytes.dup.force_encoding(Encoding::UTF_8).scrub]).to include(described_class.decode(bytes))
    end

    it 'keeps a declared EUC-JP page with bad bytes as Japanese, since a declared label is never guessed' do
      bytes = page.encode('EUC-JP').b
      (1..8).each { |index| bytes[index * 100] = "\xFF".b }

      expect(described_class.decode(bytes, 'euc-jp')).to include(japanese[0, 27])
    end

    it 'rejects a candidate that is clean on the probe but messy on the rest of the body', :aggregate_failures do
      head = "caf\xE9 ".b * 13_000
      bytes = head + page.b

      expect(bytes.bytesize).to be > 64 * 1024
      expect(described_class.decode(bytes, 'utf-8')).to eq(("caf\uFFFD " * 13_000) + page)
    end

    it 'reads a decode as Korean from one Hangul syllable in five non-ASCII characters', :aggregate_failures do
      expect(recovery.send(:korean?, "\uAC00#{"\u3131" * 4}")).to be(true)
      expect(recovery.send(:korean?, "\uAC00#{"\u3131" * 5}")).to be(false)
      expect(recovery.send(:korean?, "#{"\u3131" * 5}abc")).to be(false)
      expect(recovery.send(:korean?, 'abc')).to be(false)
    end

    it 'reads a decode as Korean only when it is clean', :aggregate_failures do
      expect(recovery.send(:korean?, "#{"\uAC00" * 99}\uFFFD")).to be(true)
      expect(recovery.send(:korean?, "#{"\uAC00" * 98}\uFFFD")).to be(false)
    end

    it 'never guesses EUC-JP when the bytes also read as Korean, and keeps Shift_JIS', :aggregate_failures do
      kana = "\u3042\u30A2\u65E5"

      expect(recovery.send(:choose, [['euc-jp', kana], %w[gbk a]], korean: true)).to be_nil
      expect(recovery.send(:choose, [['euc-jp', kana]], korean: true)).to be_nil
      expect(recovery.send(:choose, [['euc-jp', kana], ['shift_jis', kana]], korean: true)).to eq(['shift_jis', kana])
      expect(recovery.send(:choose, [['euc-jp', kana], %w[gbk a]], korean: false)).to eq(['euc-jp', kana])
    end

    it 'decodes the probe as EUC-KR only when a Japanese candidate was accepted' do
      labels = []
      decode = proc { |label, _| (labels << label) && (label == 'big5' ? 'a' * 300 : "a#{"\uFFFD" * 10}") }
      recovery.best_label('<p>'.b, 'utf-8', &decode)

      expect(labels).not_to include('euc-kr')
    end

    it 'passes the declared legacy label to the re-check' do
      bytes = page.encode('EUC-JP').b
      (1..8).each { |index| bytes[index * 100] = "\xFF".b }
      described_class.decode(bytes, 'euc-jp')

      expect(recovery).to have_received(:best_label).with(anything, 'euc-jp')
    end

    it 'does not flag Korean when the probe read as EUC-KR is not Hangul, so kana-only Japanese wins' do
      japanese = "\u3042\u65E5" * 150
      decode = proc { |label, _| { 'euc-jp' => japanese, 'euc-kr' => 'abc' }.fetch(label, "a#{"\uFFFD" * 10}") }

      expect(recovery.best_label('<p>'.b, 'utf-8', &decode)).to eq('euc-jp')
    end

    it 'abstains for EUC-JP on Hangul-rich bytes even with katakana' do
      expect(pick_with_korean("\u3042\u30A2\u65E5" * 100)).to eq('utf-8')
    end

    it 'takes Shift_JIS whenever it is the clean Japanese reading' do
      decode = proc { |label, _| { 'shift_jis' => "\u3042\u65E5" * 150 }.fetch(label, "a#{"\uFFFD" * 10}") }

      expect(recovery.best_label('<p>'.b, 'utf-8', &decode)).to eq('shift_jis')
    end

    def pick_with_korean(japanese)
      decode = proc { |label, _|
        { 'euc-jp' => japanese, 'euc-kr' => "\uAC00" * 300 }.fetch(label, "a#{"\uFFFD" * 10}")
      }
      recovery.best_label('<p>'.b, 'utf-8', &decode)
    end

    it 'takes a lone Japanese candidate without kana unless the bytes read as Korean', :aggregate_failures do
      expect(recovery.send(:choose, [['euc-jp', 'a' * 30]], korean: false)).to eq(['euc-jp', 'a' * 30])
      expect(recovery.send(:choose, [['euc-jp', 'a' * 30]], korean: true)).to be_nil
    end

    it 'does not call a Japanese candidate without kana Japanese beside another CJK candidate' do
      expect(recovery.send(:choose, [['euc-jp', 'a' * 30], ['gbk', 'a' * 30]], korean: false)).to be_nil
    end

    it 'takes a lone non-Japanese CJK candidate even when the bytes read as Korean' do
      expect(recovery.send(:choose, [['big5', 'a' * 30]], korean: true)).to eq(['big5', 'a' * 30])
    end

    it 'measures Hangul syllables against non-ASCII characters, not against all characters' do
      expect(recovery.send(:korean?, "\uAC00#{"\u3131" * 4}#{'a' * 100}")).to be(true)
    end

    it 'does not pick an exotic charset for random binary' do
      bytes = Random.new(7).bytes(4000)

      expect(described_class.decode(bytes)).to eq(bytes.dup.force_encoding(Encoding::UTF_8).scrub)
    end

    it 'never chooses an ISO-2022 candidate for a body with an escape sequence', :aggregate_failures do
      bytes = "\e$B#{'F|K\\8l' * 200}\e(B".b

      expect(described_class.decode(bytes)).to be_valid_encoding
      expect(recovery.send(:candidates, bytes, 'utf-8')).to eq(%w[utf-8 windows-1252 shift_jis euc-jp gbk big5])
    end

    it 'scores at most the head of a large body' do
      expect(sample_sizes(page.encode('Shift_JIS').b * 100)).to eq([64 * 1024])
    end

    def sample_sizes(bytes)
      sizes = []
      recovery.best_label(bytes, 'utf-8') do |_label, sample|
        sizes << sample.bytesize
        ''
      end
      sizes.uniq
    end
  end

  describe Html2rss::RequestService::Charset::Windows1258 do
    it 'maps all 256 bytes, ASCII below 0x80 and the WHATWG index above' do
      expect(described_class::TABLE.size).to eq(256)
    end

    it 'holds the 128-entry WHATWG index' do
      expect(described_class::INDEX.size).to eq(128)
    end

    it 'matches every entry of the WHATWG index-windows-1258.txt' do
      expected = File.readlines('spec/fixtures/windows_1258_index.txt', chomp: true, encoding: 'UTF-8').map do |line|
        line.split("\t")[1].hex
      end
      expect(described_class::INDEX).to eq(expected)
    end
  end
end
