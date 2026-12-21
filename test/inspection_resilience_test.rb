# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "json"
require_relative "support/inspection_fixture"

class InspectionResilienceTest < Minitest::Test
  include InspectionFixture

  def replace_in(file, from, to)
    path = File.join(@directory, file)
    text = File.read(path)
    assert text.sub!(from, to)
    File.write(path, text)
  end

  def test_missing_asset_identifiers_do_not_hide_later_assets
    ["", "<Id/>", "<Id>urn:uuid:</Id>"].each do |replacement|
      with_inspection_fixture do
        replace_in("ASSETMAP", "<Id>urn:uuid:#{fixture_uuid(4)}</Id>", replacement)
        replace_in("PKL.xml", "<Id>urn:uuid:#{fixture_uuid(4)}</Id>", replacement)
        result = inspect_fixture(hashes: true)
        assert result[:errors].any? { |e| e.start_with?("AM ") && e.include?("Asset Id missing") }
        assert result[:errors].any? { |e| e.start_with?("PKL ") && e.include?("Asset Id missing") }
        run = result[:inspection_run]
        assert_equal 2, run.assets.fetch(fixture_uuid(5)).packing_lists.first.assets.size
        refute run.assets.key?("")
      end
    end
  end

  def test_broken_cpl_identity_does_not_create_another_composition
    ["", "<Id/>", "<Id>urn:uuid:#{fixture_uuid(7)}</Id>"].each do |replacement|
      with_inspection_fixture do
        replace_in("CPL.xml", "<Id>urn:uuid:#{fixture_uuid(3)}</Id>", replacement)
        write_package
        result = inspect_fixture
        assert result[:errors].any? { |e| e.include?("CPL #{fixture_uuid(3)}: Document Id") }
        models = result[:inspection_run].compositions
        assert_equal [fixture_uuid(3)], models.keys
        assert_equal :error, models.values.first.checks.find { |c| c.kind == :composition }.status
      end
    end
  end

  def test_cpl_id_case_difference_preserves_the_listed_key
    with_inspection_fixture do
      listed = fixture_uuid(3).sub("0000", "abcd")
      replace_in("CPL.xml", fixture_uuid(3), listed.upcase)
      replace_in("ASSETMAP", fixture_uuid(3), listed)
      replace_in("PKL.xml", fixture_uuid(3), listed)
      result = inspect_fixture
      assert_empty result[:errors]
      assert_equal [listed], result[:inspection_run].compositions.keys
      assert_equal :complete, result[:inspection_run].compositions.fetch(listed).completeness_status
    end
  end

  def test_missing_reel_asset_id_is_broken_even_with_schema_disabled
    with_inspection_fixture do
      replace_in("CPL.xml", "<Id>urn:uuid:#{fixture_uuid(10)}</Id>", "")
      replace_in("CPL.xml", "<Id>urn:uuid:#{fixture_uuid(4)}</Id>", "")
      write_package
      result = inspect_fixture
      assert result[:errors].any? { |e| e.include?("Reel Id missing") }
      assert result[:errors].any? { |e| e.include?("MainPicture Id missing") }
      model = result[:inspection_run].compositions.fetch(fixture_uuid(3))
      assert_match(/Broken assets/, model.complete)
    end
  end

  def test_validation_counts_only_this_compositions_errors_and_preserves_completeness
    with_inspection_fixture do
      xml = File.read(File.join(@directory, "CPL.xml"))
      File.write(File.join(@directory, "other.xml"), xml.sub(fixture_uuid(3), fixture_uuid(7)))
      replace_in("CPL.xml", "Metadata test", "")
      write_package(assets: [[3, "CPL.xml", "text/xml;asdcpKind=CPL"], [7, "other.xml", "text/xml;asdcpKind=CPL"],
        [4, "picture.mxf", "application/x-smpte-mxf;asdcpKind=Picture"],
        [5, "sound.mxf", "application/x-smpte-mxf;asdcpKind=Sound"]])
      models = inspect_fixture[:inspection_run].compositions
      bad, good = models.values_at(fixture_uuid(3), fixture_uuid(7))
      assert_equal :complete, bad.completeness_status
      check = bad.checks.find { |c| c.kind == :composition }
      assert_equal :error, check.status
      assert_includes check.message, "ContentTitleText is empty"
      assert_equal :ok, good.checks.find { |c| c.kind == :composition }.status
    end
  end

  def test_shared_asset_dictionary_preserves_the_declaring_assetmap
    with_inspection_fixture do
      write_package(assets: [[3, "CPL.xml", "text/xml;asdcpKind=CPL"],
        [5, "sound.mxf", "application/x-smpte-mxf;asdcpKind=Sound"]])
      root = @directory
      @directory = File.join(root, "picture-package")
      Dir.mkdir(@directory)
      File.rename(File.join(root, "picture.mxf"), File.join(@directory, "picture.mxf"))
      write_package(assets: [[4, "picture.mxf", "application/x-smpte-mxf;asdcpKind=Picture"]])
      replace_in("ASSETMAP", fixture_uuid(1), fixture_uuid(6))
      %w[ASSETMAP PKL.xml].each { |file| replace_in(file, fixture_uuid(2), fixture_uuid(7)) }
      @directory = root

      run = inspect_fixture("--as-asset-store")[:inspection_run]
      assert_equal :complete, run.compositions.fetch(fixture_uuid(3)).completeness_status
      [[1, 2], [6, 7]].each do |am_id, pkl_id|
        am = run.assetmaps.fetch(fixture_uuid(am_id))
        pkl = run.packing_lists.fetch(fixture_uuid(pkl_id))
        assert_same am, pkl.assetmap
        assert_equal [pkl], am.packing_lists
      end
    end
  end

  def test_schema_failure_is_a_finding_but_cancellation_propagates
    runtime = Runtime.allocate
    findings = DcpInspect::Inspection::Findings.new
    validate = -> { runtime.send(:validate_document_schema, findings, nil, nil, nil, "CPL", model: nil, inspection_run: nil) }
    failure = Interrupt.new
    runtime.define_singleton_method(:schema_validate_xml) { |*| raise failure }
    assert_raises(Interrupt) { validate.call }
    assert_empty findings.errors
    failure = RuntimeError.new("bad schema")
    refute validate.call.first
    assert_includes findings.errors.first, "bad schema"
  end

  def test_elapsed_time_uses_seconds
    Dir.mktmpdir do |directory|
      now = Time.now
      options = DcpInspect::Configuration.quick(verbosity: ["quiet"])
      with_tool_method(:asdcplib_version, -> { [2, 13, 2] }) do
        runtime = Runtime.new(options: options, stdout: StringIO.new, started_at: now - 65)
        runtime.define_singleton_method(:elapsed_time) { super(now) }
        result = runtime.call(directory)
        assert_includes result[:info].grep(/asdcplib/).first, "(00:01:05)"
      end
    end
  end

  def test_missing_namespaces_are_reported
    {"ASSETMAP" => V::Interop_am, "PKL.xml" => V::Interop_pkl, "CPL.xml" => V::Interop_cpl}.each do |file, ns|
      with_inspection_fixture do
        replace_in(file, " xmlns='#{ns}'", "")
        result = inspect_fixture
        assert result[:errors].any? { |e| e.include?("namespace") }, result[:errors].inspect
      end
    end
  end

  def test_cli_writes_result_for_malformed_metadata
    with_inspection_fixture do
      replace_in("CPL.xml", " xmlns='#{V::Interop_cpl}'", "")
      replace_in("PKL.xml", "<Id>urn:uuid:#{fixture_uuid(4)}</Id>", "<Id/>")
      path = File.join(@directory, "result.json")
      out, err, status = Open3.capture3(RbConfig.ruby, DcpInspect.executable, "--nh", "--na", "--dump-result", path, @directory)
      assert_equal 1, status.exitstatus, out + err
      errors = JSON.parse(File.read(path)).fetch("errors")
      assert errors.any? { |e| e.include?("Asset Id missing") }
      assert errors.any? { |e| e.include?("Document namespace missing") }
    end
  end
end
