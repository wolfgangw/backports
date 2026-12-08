# frozen_string_literal: true
require 'minitest/autorun'
require_relative 'support/inspection_fixture'

class XmlConstraintsTest < Minitest::Test
  include InspectionFixture
  Constraints = DcpInspect::Inspection::XmlConstraints
  UTF16 = %(<?xml version="1.0" encoding="UTF-16"?>\n<DCSubtitle/>)

  def check(data, profile = :smpte)
    Constraints.findings(data.b, Nokogiri::XML(data.b), profile)
  end

  def assert_finding(severity, pattern, data, profile = :smpte)
    found = check(data, profile)
    assert found.any? { |level, message| level == severity && message.match?(pattern) }, "#{data.inspect} (#{profile}): #{found.inspect}"
  end

  def encoded(text, encoding = Encoding::UTF_16LE, bom: true)
    "#{"\uFEFF" if bom}#{text}".encode(encoding)
  end

  def test_compliant_documents_have_no_findings
    ['', ' standalone="no"'].product(%i[smpte interop cinecanvas]).each do |standalone, profile|
      assert_empty check(%(<?xml version="1.0" encoding="UTF-8"#{standalone}?>\n<a xmlns="urn:x">é</a>), profile)
    end
    ['', "\n", "\r\n", "\n\n"].each { |ending| assert_empty check("#{XML_PROLOG}<a/>#{ending}") }
  end

  def test_encoding_is_detected_from_the_bytes
    assert_equal ['UTF-8', nil], Constraints.detect('<a/>'.b).first(2)
    assert_equal ['UTF-8', nil], Constraints.detect(" \n<a/>".b).first(2)
    assert_equal ['UTF-8', 'UTF-8'], Constraints.detect("\uFEFF<a/>".b).first(2)
    [Encoding::UTF_16LE, Encoding::UTF_16BE, Encoding::UTF_32LE, Encoding::UTF_32BE].each do |encoding|
      assert_equal [encoding.name, encoding.name], Constraints.detect(encoded('<a/>', encoding).b).first(2)
      assert_equal [encoding.name, nil], Constraints.detect(encoded('<a/>', encoding, bom: false).b).first(2)
    end
    ['', '<', "\x00\x00<a/>", 'plain text', "\xFF\xFEplain"].each do |data|
      assert_nil Constraints.detect(data.b).first, data.inspect
    end
    assert_finding :hint, /could not be determined.*assuming UTF-8/, 'plain text'
  end

  def test_utf8_is_required_outside_cinecanvas
    %i[smpte interop].each do |profile|
      assert_finding :error, /Encoded as UTF-16LE; UTF-8 is required/, encoded(UTF16), profile
      assert_finding :error, /encoding is "UTF-16", the content is UTF-16LE; expected "UTF-8"/, encoded(UTF16), profile
      assert_finding :error, /Not valid UTF-8 at byte offset #{XML_PROLOG.bytesize + 3}: E9/, "#{XML_PROLOG}<a>\xE9</a>\n", profile
    end
  end

  def test_declaration_must_name_the_detected_encoding
    {
      '<a/>' => /XML declaration is missing/,
      %(<?xml version="1.0"?>\n<a/>) => /XML declaration has no encoding/,
      %(<?xml version="1.0" encoding="ISO-8859-1"?>\n<a/>) => /encoding is "ISO-8859-1", the content is UTF-8/
    }.each do |data, pattern|
      %i[smpte interop cinecanvas].each { |profile| assert_finding :error, pattern, data, profile }
    end
    lower = %(<?xml version="1.0" encoding="utf-8"?>\n<a/>)
    { smpte: :hint, interop: :hint, cinecanvas: :error }.each do |profile, severity|
      assert_equal [severity], check(lower, profile).map(&:first), profile.to_s
    end
  end

  def test_version_other_than_1_0_is_an_error_for_every_profile
    %i[smpte interop cinecanvas].each do |profile|
      assert_finding :error, /version "1.1"/, %(<?xml version="1.1" encoding="UTF-8"?>\n<a/>), profile
    end
  end

  def test_prohibited_markup_is_a_hint_for_every_profile
    {
      "#{XML_PROLOG}<!DOCTYPE a [<!ELEMENT a (#PCDATA)><!ATTLIST a b CDATA #IMPLIED>]>\n<a/>" => /Prohibited DOCTYPE, ELEMENT, ATTLIST present/,
      "#{XML_PROLOG}<a><![CDATA[x]]></a>" => /Prohibited CDATA present/
    }.each do |data, pattern|
      %i[smpte interop cinecanvas].each do |profile|
        assert_equal [:hint], check(data, profile).map(&:first), data
        assert_finding :hint, pattern, data, profile
      end
    end
  end

  def test_document_starts_with_the_xml_declaration
    %i[smpte interop cinecanvas].each do |profile|
      assert_equal [:error], check(' <a/>', profile).map(&:first)
      assert_finding :error, /Document does not start with '<'; expected <\?xml/, ' <a/>', profile
      assert_finding :error, /Document does not start with '<'/, "\n#{XML_PROLOG}<a/>", profile
      assert_finding :error, /Document does not start with '<'/, "\uFEFF\n<a/>", profile
      assert_finding :error, /XML declaration is missing; expected <\?xml/, %(<?xml-stylesheet href="a.xsl"?>\n<a/>), profile
    end
  end

  def test_markup_is_judged_on_the_parsed_document
    assert_empty check("#{XML_PROLOG}<?note <!DOCTYPE root> <![CDATA[ ?>\n<!-- <!DOCTYPE a> <![CDATA[ -->\n<a/>")
  end

  def test_prefixes_in_the_top_level_namespace_are_hints
    {
      %(<p:a xmlns:p="urn:x"/>) => /: 1, first p:a /,
      %(<root xmlns="urn:a" xmlns:a="urn:a"><a:child/></root>) => /: 1, first a:child /,
      %(<am:AssetMap xmlns:am="urn:a"><am:Id/><am:AssetList/></am:AssetMap>) => /: 3, first am:AssetMap /
    }.each do |markup, pattern|
      %i[smpte interop].each do |profile|
        assert_equal [:hint], check(XML_PROLOG + markup, profile).map(&:first), markup
        assert_finding :hint, pattern, XML_PROLOG + markup, profile
      end
    end
    assert_empty check(%(#{XML_PROLOG}<root xmlns="urn:a"><b:child xmlns:b="urn:b"><b:leaf/></b:child></root>))
  end

  def test_standalone_yes_is_a_hint_stating_whether_the_claim_holds
    yes = %(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n)
    %i[smpte interop cinecanvas].each do |profile|
      assert_equal [:hint], check("#{yes}<a/>", profile).map(&:first)
      assert_finding :hint, /standalone="yes": there is no DOCTYPE/, "#{yes}<a/>", profile
    end
    assert_finding :hint, /standalone="yes": the DOCTYPE names an external subset/, %(#{yes}<!DOCTYPE a SYSTEM "a.dtd">\n<a/>)
  end

  def test_byte_order_mark_must_agree_with_the_content
    assert_equal [:hint], check("\uFEFF#{XML_PROLOG}<a/>").map(&:first)
    swapped = "\xFE\xFF".b + encoded(UTF16, bom: false).b
    assert_finding :error, /Byte Order Mark is UTF-16BE but the content is UTF-16LE/, swapped, :cinecanvas
  end

  # commit 2
  def test_cinecanvas_accepts_utf16_in_either_byte_order
    [Encoding::UTF_16LE, Encoding::UTF_16BE].each do |order|
      assert_empty check(encoded(UTF16, order), :cinecanvas)
      assert_equal [:hint], check(encoded(UTF16, order, bom: false), :cinecanvas).map(&:first)
      assert_finding :hint, /#{order.name} without Byte Order Mark/, encoded(UTF16, order, bom: false), :cinecanvas
    end
    assert_equal [:hint], check("\uFEFF#{XML_PROLOG}<DCSubtitle/>", :cinecanvas).map(&:first)
  end

  # commit 2
  def test_cinecanvas_encoding_name_is_utf8_or_utf16_exactly
    %w[UTF-16LE UTF-16BE utf-16 UTF-8 ISO-8859-1].each do |name|
      assert_finding :error, /XML declaration encoding/, encoded(UTF16.sub('UTF-16', name)), :cinecanvas
    end
    assert_finding :error, /encoding is "UTF-16", the content is UTF-8/, UTF16, :cinecanvas
  end

  def test_prohibited_markup_is_a_hint_in_interop_and_smpte_composition_playlists
    [V::Interop_cpl, V::Smpte_cpl].each do |namespace|
      with_inspection_fixture do
        write_cpl(namespace: namespace)
        path = File.join(@directory, 'CPL.xml')
        File.write(path, File.read(path).sub('Metadata test', '<![CDATA[Metadata test]]>'))
        write_package
        result = inspect_fixture
        prohibited = ->(message) { message.start_with?("CPL #{fixture_uuid(3)}: Prohibited CDATA present") }
        assert result[:hints].any?(&prohibited), result[:hints].inspect
        refute result[:errors].any?(&prohibited), result[:errors].inspect
        composition = result[:inspection_run].compositions.values.first
        assert composition.checks.any? { |check| check.kind == :xml_constraints && check.status == :hint }
      end
    end
  end

  def test_missing_encoding_is_an_error_in_interop_assetmap_packing_list_and_composition_playlist
    with_inspection_fixture do
      documents = { 'ASSETMAP' => "AM #{fixture_uuid(1)}", 'PKL.xml' => "PKL #{fixture_uuid(2)}", 'CPL.xml' => "CPL #{fixture_uuid(3)}" }
      documents.each_key do |file|
        path = File.join(@directory, file)
        File.write(path, File.read(path).sub(' encoding="UTF-8"', ''))
      end
      errors = inspect_fixture[:errors]
      documents.each_value do |prefix|
        assert errors.any? { |message| message.start_with?("#{prefix}: XML declaration has no encoding") }, errors.inspect
      end
    end
  end
end
