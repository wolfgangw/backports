# frozen_string_literal: true
require 'minitest/autorun'
require 'open3'
require_relative 'support/inspection_fixture'

class SubtitleInspectionTest < Minitest::Test
  include InspectionFixture

  def runtime(schema: false)
    flags = ['--nh', '--na']
    flags << '--no-schema' unless schema
    instance = Runtime.new(options: DcpInspect::CLI::Options.parse(flags), stdout: StringIO.new)
    instance.instance_variable_set(:@package_dir, @directory)
    instance
  end

  def test_interop_resources_use_exact_relative_paths_and_assetmap_membership
    with_inspection_fixture do
      FileUtils.mkdir_p(File.join(@directory, 'subs'))
      path = File.join(@directory, 'subs', 'subtitle.xml')
      png = "\x89PNG\r\n\x1a\n".b + [13].pack('N') + 'IHDR' + [1920, 80].pack('NN')
      File.binwrite(File.join(@directory, 'subs', 'line[1].png'), png)
      File.write(File.join(@directory, 'subs', 'line1.png'), 'decoy')
      xml = Nokogiri::XML("<DCSubtitle><SubtitleID>#{fixture_uuid(6)}</SubtitleID><ReelNumber>1</ReelNumber><Language>en</Language><Subtitle SpotNumber='1' TimeIn='00:00:01:000' TimeOut='00:00:02:000'><Image>line%5B1%5D.png</Image></Subtitle></DCSubtitle>")
      result = runtime.inspect_subtitle_document(xml, path, { 'image' => 'subs/line[1].png' }, {})
      assert_empty result[:findings]
      result = runtime.inspect_subtitle_document(xml, path, { 'decoy' => 'subs/line1.png' }, {})
      assert result[:findings].any? { |f| f[:code] == 'timed-text.resource.missing' }
    end
  end

  def test_encrypted_subtitles_are_explicitly_unchecked
    with_inspection_fixture do
      result = runtime.inspect_embedded_subtitle('nonexistent.mxf', { 'EncryptedEssence' => 'Yes' }, {}, {})
      assert_equal :hint, result[:findings].first[:severity]
      assert_equal 'timed-text.encrypted.unchecked', result[:findings].first[:code]
    end
  end

  def embedded_schema_findings(edition, issue_date: '2026-10-03T00:00:00Z')
    xml = Nokogiri::XML(<<~XML)
      <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/#{edition}/DCST">
        <Id>urn:uuid:#{fixture_uuid(6)}</Id><ContentTitleText>Schema test</ContentTitleText>
        <IssueDate>#{issue_date}</IssueDate><EditRate>24 1</EditRate><TimeCodeRate>24</TimeCodeRate>
        #{'<DisplayType>subtitle</DisplayType>' if edition == 2014}
        #{%(<LoadFont ID="Main">urn:uuid:#{fixture_uuid(7)}</LoadFont>) if edition == 2007}
        <SubtitleList><Subtitle TimeIn="00:00:01:00" TimeOut="00:00:02:00"><Text>Hello</Text></Subtitle></SubtitleList>
      </SubtitleReel>
    XML
    result = runtime(schema: true).inspect_subtitle_document(xml, 'subtitle.xml', {}, {}, embedded: true)
    result[:findings].select { |finding| finding[:code].start_with?('timed-text.schema.') }
  end

  def test_embedded_2007_and_2014_schema_selection
    with_inspection_fixture do
      [2007, 2014].each do |edition|
        assert_empty embedded_schema_findings(edition), edition.to_s
        findings = embedded_schema_findings(edition, issue_date: 'yesterday')
        assert findings.any? { |f| f[:code] == 'timed-text.schema.invalid' && f[:severity] == :error && f[:message].include?('IssueDate') }, findings.inspect
      end
    end
  end

  def test_unknown_embedded_subtitle_namespace_reports_unchecked
    with_inspection_fixture do
      findings = embedded_schema_findings('unknown')
      assert_equal [['timed-text.schema.unchecked', :hint]], findings.map { |f| f.values_at(:code, :severity) }
    end
  end

  def test_native_smpte_extraction_resources_identity_and_schema
    skip 'asdcp-wrap unavailable' unless system('asdcp-wrap', '-V', out: File::NULL, err: File::NULL)
    with_inspection_fixture do
      resource_id = fixture_uuid(7)
      png = [ '89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000b49444154789c636000020000050001a5f645400000000049454e44ae426082' ].pack('H*')
      File.binwrite(File.join(@directory, resource_id), png)
      xml = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2010/DCST">
          <Id>urn:uuid:#{fixture_uuid(6)}</Id><ContentTitleText>Extraction test</ContentTitleText>
          <IssueDate>2026-10-03T00:00:00Z</IssueDate><ReelNumber>1</ReelNumber><Language>en</Language>
          <EditRate>24 1</EditRate><TimeCodeRate>24</TimeCodeRate><StartTime>00:00:00:00</StartTime>
          <SubtitleList><Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:10:00">
            <Image Halign="center" Hposition="0" Valign="bottom" Vposition="10">urn:uuid:#{resource_id}</Image>
          </Subtitle></SubtitleList>
        </SubtitleReel>
      XML
      source, mxf = File.join(@directory, 'source.xml'), File.join(@directory, 'subtitle.mxf')
      File.write(source, xml)
      _stdout, stderr, status = Open3.capture3('asdcp-wrap', '-L', '-a', fixture_uuid(8), source, mxf)
      assert status.success?, stderr
      meta = Runtime::MxfTools.mxf_inspect(mxf)
      context = { document_id: meta['AssetID'], descriptor_rate: Rational(24), intrinsic: 240,
        edit_rate: Rational(24), kind: 'MainSubtitle', declared_resources: { resource_id => 'image/png' } }
      result = runtime(schema: true).inspect_embedded_subtitle(mxf, meta, {}, context)
      assert_empty result[:findings]
      assert_equal 1, result[:summary][:resources].size
      assert_equal '10/1', result[:summary][:last_time_out]
      assert_equal fixture_uuid(6), meta['AssetID']
      refute_equal meta['AssetUUID'], meta['AssetID']
      bad = runtime.inspect_embedded_subtitle(mxf, meta, {}, context.merge(document_id: fixture_uuid(99)))
      assert bad[:findings].any? { |f| f[:code] == 'timed-text.id.mismatch' }
      undeclared = runtime.inspect_embedded_subtitle(mxf, meta, {}, context.merge(declared_resources: {}))
      assert undeclared[:findings].any? { |f| f[:code] == 'timed-text.resource.not-in-descriptor' }

      @metadata['subtitle.mxf'] = meta
      @metadata.each_value { |asset| asset['Label Set Type'] = 'SMPTE' }
      write_cpl(namespace: V::Smpte_cpl, reels: [reference('MainPicture', 4) + reference('MainSound', 5) + reference('MainSubtitle', 8)])
      write_package(assets: [[3, 'CPL.xml', 'text/xml'], [4, 'picture.mxf', 'application/mxf'], [5, 'sound.mxf', 'application/mxf'], [8, 'subtitle.mxf', 'application/mxf']])
      pkl_path = File.join(@directory, 'PKL.xml')
      File.write(pkl_path, File.read(pkl_path).sub(V::Interop_pkl, V::Smpte_pkl))
      am_path = File.join(@directory, 'ASSETMAP')
      File.write(am_path, File.read(am_path).sub(V::Interop_am, V::Smpte_am).sub('<PackingList/>', '<PackingList>true</PackingList>'))
      File.rename(am_path, am_path + '.xml')
      inspection = inspect_fixture
      assert_empty inspection[:errors]
      composition = inspection[:inspection_run].compositions.values.first
      assert composition.checks.any? { |check| check.kind == :subtitles && check.status == :ok }
    end
  end

  def interop_schema_findings(body, version: '1.1', time_out: '00:00:02:000')
    xml = Nokogiri::XML(<<~XML)
      <DCSubtitle#{%( Version="#{version}") if version}>
        <SubtitleID> #{fixture_uuid(6)} </SubtitleID><MovieTitle>Schema test</MovieTitle>
        <ReelNumber>1</ReelNumber><Language>English</Language>
        <LoadFont Id="theFont" URI="font.ttf">  </LoadFont>
        <Font Id="theFont" Color="ffffffff" EffectColor="FF000000" Size="42">
          <Subtitle SpotNumber="1" TimeIn="00:00:01:000" TimeOut="#{time_out}" FadeUpTime="20">#{body}</Subtitle>
        </Font>
      </DCSubtitle>
    XML
    result = runtime(schema: true).inspect_subtitle_document(xml, File.join(@directory, 'subtitle.xml'), {}, {})
    result[:findings].select { |finding| finding[:code].start_with?('timed-text.schema.') }
  end

  def test_interop_schema_accepts_cinecanvas_forms_and_rejects_smpte_spelling
    with_inspection_fixture do
      assert_empty interop_schema_findings('<Text HAlign="center" VAlign="bottom" VPosition="20.00">a<Space Size="2.5em"/><Ruby><Rb>b</Rb><Rt Size="0.5em" Position="before" Offset="0.5em" Spacing="0em">c</Rt></Ruby><Rotate Direction="right">d</Rotate></Text>')
      findings = interop_schema_findings('<Text Halign="center">a</Text>')
      assert findings.any? { |f| f[:code] == 'timed-text.schema.invalid' && f[:message].include?('Halign') }, findings.inspect
    end
  end

  def test_interop_schema_leaves_tick_and_em_ranges_to_the_inspector
    with_inspection_fixture do
      assert_empty interop_schema_findings('<Text>a<Space Size="-0.5em"/></Text>', time_out: '00:00:02:250')
      findings = interop_schema_findings('<Text>a<Space Size="-0.5"/></Text>', time_out: '00:61:02:000')
      %w[Size TimeOut].each do |name|
        assert findings.any? { |f| f[:code] == 'timed-text.schema.invalid' && f[:message].include?(name) }, findings.inspect
      end
    end
  end

  def test_interop_schema_follows_dcsubtitle_version
    with_inspection_fixture do
      ruby = '<Text>a<Ruby><Rb>b</Rb><Rt>c</Rt></Ruby></Text>'
      assert_empty interop_schema_findings(ruby, version: '1.1')
      ['1.0', nil].each do |version|
        findings = interop_schema_findings(ruby, version: version)
        assert findings.any? { |f| f[:code] == 'timed-text.schema.invalid' && f[:message].include?('Ruby') }, findings.inspect
      end
      assert_empty interop_schema_findings('<Text>a</Text>', version: '1.0')
      missing = interop_schema_findings('<Text>a</Text>', version: nil)
      assert_equal [['timed-text.schema.version-missing', :hint]], missing.map { |f| f.values_at(:code, :severity) }
      unknown = interop_schema_findings('<Text>a</Text>', version: '2.0')
      assert_equal [['timed-text.schema.unchecked', :hint]], unknown.map { |f| f.values_at(:code, :severity) }
    end
  end

  def test_unknown_interop_version_keeps_shared_schema_findings
    with_inspection_fixture do
      xml = Nokogiri::XML(<<~XML)
        <DCSubtitle Version="2.0">
          <SubtitleID>#{fixture_uuid(6)}</SubtitleID>
          <ReelNumber>1</ReelNumber><Language>English</Language>
          <Subtitle TimeIn="00:00:01.5" TimeOut="00:00:03.5">
            <Text><Ruby><Rb>b</Rb><Rt>c</Rt></Ruby></Text>
          </Subtitle>
        </DCSubtitle>
      XML
      path = File.join(@directory, 'subtitle.xml')
      runner = runtime(schema: true)
      inspect = ->(instance) { instance.inspect_subtitle_document(xml, path, {}, {})[:findings] }
      findings = inspect.call(runner)
      assert_equal 1, findings.count { |f| f[:code] == 'timed-text.version.invalid' && f[:severity] == :error }
      assert_equal 1, findings.count { |f| f[:code] == 'timed-text.schema.unchecked' && f[:severity] == :hint }
      errors = findings.select { |f| f[:code] == 'timed-text.schema.invalid' }
      assert_equal 1, errors.size
      assert_match(/MovieTitle/, errors.first[:message])
      assert_equal 3, errors.first[:line]

      # After the sequence error is fixed, both schemas can reach Subtitle.
      xml.at_xpath('//ReelNumber').add_previous_sibling('<MovieTitle>Test</MovieTitle>')
      errors = inspect.call(runner).select { |f| f[:code] == 'timed-text.schema.invalid' }
      assert_equal 1, errors.size
      assert_match(/SpotNumber/, errors.first[:message])
      assert_equal '2.0', xml.root['Version']
      valid, messages = runner.schema_validate_xml(xml, path)
      refute valid
      assert messages.any? { |message| message.include?('SpotNumber') }
      refute messages.any? { |message| message.include?('no namespace') }

      skipped = inspect.call(runtime(schema: false))
      assert skipped.any? { |f| f[:code] == 'timed-text.version.invalid' }
      refute skipped.any? { |f| f[:code].start_with?('timed-text.schema.') }
    end
  end

  def test_xml_constraints_follow_the_subtitle_format
    with_inspection_fixture do
      constraints = lambda do |data, **options|
        result = runtime.inspect_subtitle_document(Nokogiri::XML(data), 'subtitle.xml', {}, {}, data: data, **options)
        refute result[:findings].any? { |f| f[:code] == 'timed-text.root.invalid' }, result[:findings].inspect
        result[:findings].select { |f| f[:code] == 'timed-text.xml-constraints' }
      end
      utf16 = ->(xml) { "\uFEFF<?xml version=\"1.0\" encoding=\"UTF-16\"?>\n#{xml}".encode(Encoding::UTF_16LE).b }
      interop = "<DCSubtitle><SubtitleID>#{fixture_uuid(6)}</SubtitleID><ReelNumber>1</ReelNumber><Language>en</Language><Subtitle SpotNumber='1' TimeIn='00:00:01:000' TimeOut='00:00:02:000'><Text>Hello</Text></Subtitle></DCSubtitle>"
      assert_empty constraints.call(utf16.call(interop))
      missing = constraints.call(interop.b)
      assert_equal [:hint], missing.map { |f| f[:severity] }
      assert_includes missing.first[:message], 'XML declaration is missing'

      smpte = "<SubtitleReel xmlns='http://www.smpte-ra.org/schemas/428-7/2010/DCST'><Id>urn:uuid:#{fixture_uuid(6)}</Id><ContentTitleText>Test</ContentTitleText><IssueDate>2026-10-03T00:00:00Z</IssueDate><EditRate>24 1</EditRate><TimeCodeRate>24</TimeCodeRate><SubtitleList><Subtitle TimeIn='00:00:01:00' TimeOut='00:00:02:00'><Text>Hello</Text></Subtitle></SubtitleList></SubtitleReel>"
      found = constraints.call(utf16.call(smpte), embedded: true)
      assert found.any? { |f| f[:severity] == :error && f[:message].include?('UTF-8 is required') }, found.inspect
    end
  end

  def test_bracketed_main_subtitle_text_prompts_a_review_hint
    with_inspection_fixture do
      texts = ['[door slams]', 'Hello', '(LAUGHS)', '<Font Italic="yes">/</Font>music<Font Italic="yes">/</Font>']
      spots = texts.each_with_index.map do |text, index|
        "<Subtitle SpotNumber='#{index + 1}' TimeIn='00:00:0#{index + 1}:000' TimeOut='00:00:0#{index + 1}:200'><Text>#{text}</Text></Subtitle>"
      end.join
      File.write(File.join(@directory, 'subtitle.xml'), "<DCSubtitle><SubtitleID>#{fixture_uuid(6)}</SubtitleID><ReelNumber>1</ReelNumber><Language>English</Language>#{spots}</DCSubtitle>")
      write_cpl(reels: [reference('MainPicture', 4) + reference('MainSound', 5) + reference('MainSubtitle', 6)])
      write_package(assets: [[3, 'CPL.xml', 'text/xml;asdcpKind=CPL'], [4, 'picture.mxf', 'application/x-smpte-mxf;asdcpKind=Picture'], [5, 'sound.mxf', 'application/x-smpte-mxf;asdcpKind=Sound'], [6, 'subtitle.xml', 'text/xml;asdcpKind=Subtitle']])
      result = inspect_fixture
      assert_empty result[:errors]
      refute result[:info].any? { |message| message.include?('open captions') }
      hint = result[:hints].find { |message| message.include?('This may indicate open captions') }
      assert_includes hint, '3 of 4 Text elements (75.0%)'
      assert_includes hint, '50%: reel 1 at 00:00:03:00, composition position 00:00:03:00: "(LAUGHS)"'
      assert_includes hint, '75%: reel 1 at 00:00:04:00, composition position 00:00:04:00: "/music/"'
      check = result[:inspection_run].compositions.values.first.checks.find { |c| c.kind == :open_captions }
      assert_equal :hint, check.status
      assert_equal 3, check.details[:bracketed]
    end
  end

  def test_caption_samples_follow_each_reels_trim_and_exclude_foreign_main_subtitle
    with_inspection_fixture do
      # Reuse the track in two 5 s reels. The cue at 4 s crosses the second
      # reel's entry at 5 s. A third, foreign-namespace reference must not count.
      spots = [[0, 1, '[outside]'], [2, 3, 'Dialogue'], [4, 6, '[music]'], [7, 8, '(laughs)']].map.with_index do |(start, finish, text), index|
        "<Subtitle SpotNumber='#{index + 1}' TimeIn='00:00:0#{start}:000' TimeOut='00:00:0#{finish}:000'><Text>#{text}</Text></Subtitle>"
      end.join
      File.write(File.join(@directory, 'subtitle.xml'), "<DCSubtitle><SubtitleID>#{fixture_uuid(6)}</SubtitleID><ReelNumber>1</ReelNumber><Language>English</Language>#{spots}</DCSubtitle>")
      base = reference('MainPicture', 4, duration: '120') + reference('MainSound', 5, duration: '120')
      sub = ->(entry) { reference('MainSubtitle', 6, duration: '120', entry: entry) }
      foreign = sub.call(0).sub('<MainSubtitle>', '<x:MainSubtitle xmlns:x="urn:other">').sub('</MainSubtitle>', '</x:MainSubtitle>')
      missing = reference('MainSubtitle', 7, duration: '120')
      write_cpl(reels: [base + sub.call(24), base + sub.call(120), base + foreign, base + missing])
      write_package(assets: [[3, 'CPL.xml', 'text/xml;asdcpKind=CPL'], [4, 'picture.mxf', 'application/x-smpte-mxf;asdcpKind=Picture'],
        [5, 'sound.mxf', 'application/x-smpte-mxf;asdcpKind=Sound'], [6, 'subtitle.xml', 'text/xml;asdcpKind=Subtitle']])
      result = inspect_fixture
      checks = result[:inspection_run].compositions.values.first.checks
      caption = checks.find { |c| c.kind == :open_captions }
      assert_equal [3, 4], caption.details.values_at(:bracketed, :texts)
      assert_includes caption.message, 'Inspected 2 of 3 MainSubtitle references'
      assert_includes caption.message, '50%: reel 2 at 00:00:00:00, composition position 00:00:05:00: "[music]"'
      refute_includes checks.map(&:details).inspect, '[outside]'
    end
  end
end
