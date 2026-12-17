# frozen_string_literal: true
require 'minitest/autorun'
require_relative '../lib/dcp_inspect/inspection/content_title'
require_relative 'support/inspection_fixture'

class ContentTitleTest < Minitest::Test
  include InspectionFixture
  Parser = DcpInspect::Inspection::ContentTitle
  NAME = 'Film_FTR-1-2D_S_EN-XX_INT_51_4K_DI_20250917_DLX_SMPTE_OV'

  def test_modern_and_legacy_names
    p = Parser.parse(NAME)
    assert p[:recognized]
    assert_equal '1', p[:version]
    assert_equal '4K', p[:resolution]
    assert_equal 'SMPTE', p[:standard]
    legacy = Parser.parse('NAME-OF-MOVIE_TLR1-3D_F_EN-XX_US-GB_51-EN_48_ST_20070115_FAC_i3D-ngb_OV')
    assert_equal 48, legacy[:frame_rate]
    assert_equal '2K', legacy[:resolution]
    assert_equal 'Interop', legacy[:standard]
    assert_equal '3D', legacy[:dimension]
  end

  def test_missing_fields_do_not_shift_claims
    p = Parser.parse('LolaMontez_FTR-25_S-255_DE-XX_51_2K_FMM_20190226_FMM_SMPTE_OV')
    assert_nil p[:fields][:territory]
    assert_equal '51', p[:fields][:audio]
    assert_equal 'FMM', p[:fields][:studio]
    assert_equal '20190226', p[:fields][:date]
  end

  def test_language_case_is_meaningful
    p = Parser.parse(NAME.sub('EN-XX', 'QFC-fr-FR-Fr'))
    assert_equal 'fr-CA', p[:audio_language][:tag]
    assert_equal %w[burnt-in rendered unknown], p[:subtitles].map { |s| s[:mode] }
    refute Parser.parse('A free form title')[:recognized]
    refute Parser.parse('a_' * 65)[:recognized]
    unknown = Parser.parse(NAME.sub('2D', '2d').sub('_51_', '_iab-51_'))[:unknown]
    assert_equal %w[2d iab], unknown.map { |field| field[:token] }
  end

  def test_vf_suffix_is_not_a_version_or_frame_rate
    p = Parser.parse(NAME.sub('FTR-1-2D', 'FTR-25-3D-6fl-48').sub('_OV', '_VF-1'))
    assert_equal '25', p[:version]
    assert_equal 48, p[:frame_rate]
    assert_equal 'VF-1', p[:package_type]
    assert_empty Parser.compare(p, { external_ids: ['missing'] })
    assert Parser.compare(p, { external_ids: [] }).any? { |m| m.include?('claims VF') }
  end

  def test_title_mismatch_is_a_hint_not_technical_evidence
    with_inspection_fixture do
      # Fixture filenames are intentionally unrelated to content declarations.
      path = Dir[File.join(@directory, '*.xml')].find { |f| File.read(f).include?('<CompositionPlaylist') }
      File.write(path, File.read(path).sub('Metadata test', NAME.sub('_OV', '_VF')))
      write_package
      result = inspect_fixture
      assert_empty result[:errors]
      assert result[:hints].any? { |m| m.include?('claims VF') }
      assert result[:hints].any? { |m| m.include?('standard claims SMPTE') }
    end
  end

  def track_findings(language, *tracks)
    Parser.compare(Parser.parse(NAME.sub('EN-XX', language)), { tracks: tracks })
  end

  def test_track_claims_are_compared_with_referenced_tracks
    subtitle = 'subtitles rendered at playback but no reel references MainSubtitle'
    caption = 'CCAP but reels reference ClosedCaption or MainClosedCaption'
    assert_empty track_findings('EN-XX')
    assert_empty track_findings('EN-FR', :subtitle)
    assert_empty track_findings('EN-XX-CCAP', :caption)
    assert_equal ["ContentTitleText claims #{subtitle}"], track_findings('EN-FR')
    assert_equal ['ContentTitleText does not claim subtitles rendered at playback but reels reference MainSubtitle'],
      track_findings('EN-fr', :subtitle)
    assert_equal ['ContentTitleText claims CCAP but no reel references ClosedCaption or MainClosedCaption'],
      track_findings('EN-XX-CCAP')
    # Issue #108: subtitles delivered as closed captions only.
    assert_equal ["ContentTitleText claims #{subtitle}", "ContentTitleText does not claim #{caption}"],
      track_findings('EN-FR', :caption)
  end

  def test_unknown_track_claims_are_not_compared
    assert_empty track_findings('EN-EN-CCAP', :caption) # the language may name the captions
    assert_empty track_findings('EN-XX-OCAP', :subtitle) # open captions as timed text ...
    assert_empty track_findings('EN-fr-OCAP') # ... or burnt in
    assert_empty track_findings('EN-FR-Fr') # unregistered subtitle code
    assert_empty Parser.compare(Parser.parse(NAME.sub('EN-XX', 'EN-FR')), {}) # tracks not inspected
    assert_empty Parser.compare(Parser.parse('A free form title'), { tracks: [:caption] })
    assert_empty Parser.compare(Parser.parse("CCAP-Test_#{NAME}"), { tracks: [] }) # not a naming particle
  end

  def test_language_pair_between_aspect_and_audio_resolves_issue_108
    title = 'Photophobia_FTR-1_F-178_UK-EN_51_2K_20231023_SMPTE_OV'
    parsed = Parser.parse(title)
    assert_equal 'uk', parsed[:audio_language][:tag]
    assert_equal 'en', parsed[:subtitles].first[:tag]
    assert_nil parsed[:fields][:territory]
    findings = Parser.compare(parsed, tracks: %i[picture sound caption])
    assert_equal 2, findings.size
    assert_includes findings, 'ContentTitleText claims subtitles rendered at playback but no reel references MainSubtitle'
    assert_includes findings, 'ContentTitleText does not claim CCAP but reels reference ClosedCaption or MainClosedCaption'
    assert_empty Parser.compare(Parser.parse(title.sub('UK-EN', 'UK-EN-CCAP')), tracks: [:caption])
    assert_empty Parser.compare(Parser.parse(title.sub('UK-EN', 'DE-fr')), tracks: [])
  end

  def test_unknown_language_field_never_generates_track_hints
    [NAME.sub('EN-XX_INT_', ''), NAME.sub('EN-XX_INT_51', 'UK-EN'),
     NAME.sub('EN-XX_INT', 'DE-TL'), NAME.sub('EN-XX', 'ZZZZ-EN'),
     NAME.sub('EN-XX', 'EN-CCAP-FR'), NAME.sub('EN-XX', 'EN-Fr-CCAP')].each do |name|
      parsed = Parser.parse(name)
      assert parsed[:recognized]
      assert_empty Parser.compare(parsed, tracks: []), name
      assert_empty Parser.compare(parsed, tracks: %i[caption subtitle]), name
    end
  end

  def test_flags_are_confined_to_language_suffixes
    studio = Parser.parse(NAME.sub('_DI_', '_CCAP_'))
    assert_equal 'CCAP', studio[:fields][:studio]
    assert_empty studio[:caption_flags]
    assert_empty Parser.compare(studio, tracks: [])
    %w[OCAP OPNCAP].each do |flag|
      parsed = Parser.parse(NAME.sub('EN-XX', "EN-XX-#{flag}"))
      assert_equal [flag], parsed[:caption_flags]
      assert_equal ['none'], parsed[:subtitles].map { |s| s[:mode] }
      assert_empty Parser.compare(parsed, tracks: [:subtitle])
      assert_empty Parser.compare(parsed, tracks: [])
      assert_equal 1, track_findings("EN-DE-#{flag}").size
    end
  end

  def test_closed_caption_evidence_requires_the_right_cpl_element_and_namespace
    smpte = 'http://www.smpte-ra.org/schemas/429-12/2008/TT'
    interop = 'http://www.digicine.com/PROTO-ASDCP-CC-CPL-20070926#'
    [[V::Smpte_cpl, 'ClosedCaption', smpte, true],
     [V::Interop_cpl, 'MainClosedCaption', interop, true],
     [V::Smpte_cpl, 'ClosedCaption', 'urn:other', false],
     [V::Interop_cpl, 'MainClosedCaption', 'urn:other', false],
     [V::Smpte_cpl, 'MainClosedCaption', interop, false],
     [V::Interop_cpl, 'ClosedCaption', smpte, false],
     [V::Smpte_cpl, 'MainCaption', smpte, false]].each do |cpl, kind, namespace, expected|
      with_inspection_fixture do
        caption = reference("cc:#{kind}", 6).sub(">", %Q{ xmlns:cc="#{namespace}">})
        write_cpl(namespace: cpl, reels: [reference('MainPicture', 4) + reference('MainSound', 5) + caption])
        path = File.join(@directory, 'CPL.xml')
        File.write(path, File.read(path).sub('Metadata test', NAME))
        write_package
        result = inspect_fixture
        assert_equal expected, result[:hints].any? { |m| m.include?('does not claim CCAP') }, [cpl, kind, namespace].inspect
      end
    end
  end

  def test_interop_closed_caption_mismatch_is_a_naming_hint
    with_inspection_fixture do
      caption = reference('cc:MainClosedCaption', 6).sub('<cc:MainClosedCaption>',
        '<cc:MainClosedCaption xmlns:cc="http://www.digicine.com/PROTO-ASDCP-CC-CPL-20070926#">')
      write_cpl(reels: [reference('MainPicture', 4) + reference('MainSound', 5) + caption])
      path = File.join(@directory, 'CPL.xml')
      File.write(path, File.read(path).sub('Metadata test', NAME.sub('EN-XX', 'EN-FR')))
      write_package
      result = inspect_fixture
      assert result[:hints].any? { |m| m.include?('claims subtitles rendered at playback but no reel references MainSubtitle') }
      assert result[:hints].any? { |m| m.include?('does not claim CCAP but reels reference') }
      refute result[:errors].any? { |m| m.include?('ContentTitleText') }
      naming = result[:inspection_run].compositions.values.first.checks.find { |c| c.kind == :naming }
      assert_includes naming.message, 'does not claim CCAP'
    end
  end
end
