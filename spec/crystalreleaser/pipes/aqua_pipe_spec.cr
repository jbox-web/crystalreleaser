require "../../spec_helper"

private CONFIG = <<-YAML
  release:
    github:
      owner: jbox-web
      name: toy
  aqua:
    - repository:
        owner: jbox-web
        name: aqua-registry
        branch: main
        token: "{{ .Env.AQUA_REGISTRY_TOKEN }}"
      path: pkgs/jbox-web/toy/registry.yaml
      description: A toy
  YAML

private def add(ctx, type, name : String, os : String? = nil, arch : String? = nil, wrap = "") : Nil
  ctx.artifacts.add(Crystalreleaser::Artifact.new(type, name, "dist/#{name}", os: os, arch: arch,
    extra: {"format" => "tar.gz", "binaries" => "toy", "wrap" => wrap}))
end

private def aqua_context(project, platforms, options = Crystalreleaser::Options.new, wrap = false)
  ctx = spec_context(project, options: options, env: {"AQUA_REGISTRY_TOKEN" => "aqua-secret"})
  Dir.mkdir_p(ctx.dist_path)
  platforms.each do |(os, arch)|
    base = "toy_1.2.3-rc.1_#{os}_#{arch}"
    add(ctx, Crystalreleaser::Artifact::Type::Archive, "#{base}.tar.gz", os, arch, wrap ? base : "")
  end
  add(ctx, Crystalreleaser::Artifact::Type::Checksum, "checksums.txt")
  ctx
end

private ALL = [{"linux", "amd64"}, {"linux", "arm64"}, {"darwin", "amd64"}, {"darwin", "arm64"}]

describe Crystalreleaser::Pipes::Aqua do
  it "only templates the os and arch of the name, not the same words in the project name" do
    Fixture.project(config: CONFIG) do |project|
      ctx = spec_context(project, env: {"AQUA_REGISTRY_TOKEN" => "aqua-secret"})
      Dir.mkdir_p(ctx.dist_path)
      [{"linux", "amd64"}, {"darwin", "arm64"}].each do |(os, arch)|
        add(ctx, Crystalreleaser::Artifact::Type::Archive, "linux-arm64-tool_1.2.3-rc.1_#{os}_#{arch}.tar.gz", os, arch)
      end
      Crystalreleaser::Pipes::Aqua.new.run(ctx)

      YAML.parse(File.read(project.path("dist/aqua/registry.yaml")))["packages"][0]["asset"]
        .should eq("linux-arm64-tool_{{trimV .Version}}_{{.OS}}_{{.Arch}}.tar.gz")
    end
  end

  it "does not push a pre-release with skip_upload: auto" do
    Fixture.project(config: CONFIG + "\n    skip_upload: auto\n") do |project|
      options = Crystalreleaser::Options.new
      options.publish = true
      transport = FakeTransport.new { github_response(500) }
      ctx = aqua_context(project, ALL, options)
      ctx.github_client_factory = ->(token : String) {
        Crystalreleaser::Github::Client.new(token, transport, ->(_span : Time::Span) { nil }).as(Crystalreleaser::Github::Client)
      }
      Crystalreleaser::Pipes::Aqua.new.run(ctx)
      Crystalreleaser::Pipes::AquaPush.new.run(ctx)
      transport.requests.should be_empty
      File.exists?(project.path("dist/aqua/registry.yaml")).should be_true
    end
  end

  it "does not push while the release is a draft" do
    Fixture.project(config: CONFIG.sub("release:\n", "release:\n  draft: true\n")) do |project|
      options = Crystalreleaser::Options.new
      options.publish = true
      transport = FakeTransport.new { github_response(500) }
      ctx = aqua_context(project, ALL, options)
      ctx.github_client_factory = ->(token : String) {
        Crystalreleaser::Github::Client.new(token, transport, ->(_span : Time::Span) { nil }).as(Crystalreleaser::Github::Client)
      }
      Crystalreleaser::Pipes::Aqua.new.run(ctx)
      Crystalreleaser::Pipes::AquaPush.new.run(ctx)
      transport.requests.should be_empty
      File.exists?(project.path("dist/aqua/registry.yaml")).should be_true
    end
  end

  it "derives the asset template and the environments from the archives" do
    Fixture.project(config: CONFIG) do |project|
      Crystalreleaser::Pipes::Aqua.new.run(aqua_context(project, ALL))

      YAML.parse(File.read(project.path("dist/aqua/registry.yaml"))).should eq(YAML.parse(<<-YAML))
        packages:
          - type: github_release
            repo_owner: jbox-web
            repo_name: toy
            description: A toy
            version_constraint: "true"
            asset: "toy_{{trimV .Version}}_{{.OS}}_{{.Arch}}.tar.gz"
            format: tar.gz
            files:
              - name: toy
            supported_envs: [darwin, linux]
            checksum:
              type: github_release
              asset: checksums.txt
              algorithm: sha256
        YAML
    end
  end

  # A bare `true`, `null`, `123` or `yes` is read back as a boolean, nothing,
  # a number: every value here is text.
  {"true", "null", "123", "yes", "~", "1.5"}.each do |word|
    it "writes the description #{word} as text" do
      Fixture.project(config: CONFIG.sub("description: A toy", "description: #{word.inspect}")) do |project|
        Crystalreleaser::Pipes::Aqua.new.run(aqua_context(project, ALL))
        text = File.read(project.path("dist/aqua/registry.yaml"))
        text.should contain(%(description: "#{word}"\n))
        YAML.parse(text)["packages"][0]["description"].as_s?.should eq(word)
      end
    end
  end

  it "leaves ordinary text unquoted" do
    Fixture.project(config: CONFIG) do |project|
      Crystalreleaser::Pipes::Aqua.new.run(aqua_context(project, ALL))
      File.read(project.path("dist/aqua/registry.yaml")).should contain("description: A toy\n")
    end
  end

  # A bare binary published next to the archives is another asset of the
  # same platform, under another name: the entry describes the archives.
  it "describes the tar.gz archives and leaves the bare binaries out" do
    Fixture.project(config: CONFIG) do |project|
      ctx = aqua_context(project, ALL)
      ALL.each do |(os, arch)|
        ctx.artifacts.add(Crystalreleaser::Artifact.new(Crystalreleaser::Artifact::Type::Archive, "toy-#{os}-#{arch}",
          "dist/toy-#{os}-#{arch}", os: os, arch: arch, extra: {"format" => "binary", "binaries" => "toy", "wrap" => ""}))
      end
      Crystalreleaser::Pipes::Aqua.new.run(ctx)

      package = YAML.parse(File.read(project.path("dist/aqua/registry.yaml")))["packages"][0]
      {package["asset"], package["format"]}.should eq({"toy_{{trimV .Version}}_{{.OS}}_{{.Arch}}.tar.gz", "tar.gz"})
    end
  end

  it "points at the checksum file of each asset when the checksums are split" do
    Fixture.project(config: CONFIG + "\nchecksum:\n  split: true\n") do |project|
      ctx = spec_context(project, env: {"AQUA_REGISTRY_TOKEN" => "aqua-secret"})
      Dir.mkdir_p(ctx.dist_path)
      ALL.each do |(os, arch)|
        name = "toy_1.2.3-rc.1_#{os}_#{arch}.tar.gz"
        add(ctx, Crystalreleaser::Artifact::Type::Archive, name, os, arch)
        add(ctx, Crystalreleaser::Artifact::Type::Checksum, "#{name}.sha256")
      end
      Crystalreleaser::Pipes::Aqua.new.run(ctx)

      YAML.parse(File.read(project.path("dist/aqua/registry.yaml")))["packages"][0]["checksum"].should eq(YAML.parse(<<-YAML))
        type: github_release
        asset: "{{.Asset}}.sha256"
        algorithm: sha256
        YAML
    end
  end

  # The jbox-web registry, like aqua's own, concatenates the entries of every
  # pkgs/*/registry.yaml under one `packages:` key (scripts/build-registry.sh):
  # an entry must be written the way the others are, its list indented under
  # `packages:`, or the concatenation is no longer valid YAML.
  it "writes the entry the way aqua registries do: schema comment, list indented under packages" do
    Fixture.project(config: CONFIG) do |project|
      Crystalreleaser::Pipes::Aqua.new.run(aqua_context(project, ALL))
      File.read(project.path("dist/aqua/registry.yaml")).should eq(<<-YAML)
        # yaml-language-server: $schema=https://raw.githubusercontent.com/aquaproj/aqua/main/json-schema/registry.json
        packages:
          - type: github_release
            repo_owner: jbox-web
            repo_name: toy
            description: A toy
            version_constraint: "true"
            asset: "toy_{{trimV .Version}}_{{.OS}}_{{.Arch}}.tar.gz"
            format: tar.gz
            files:
              - name: toy
            supported_envs:
              - darwin
              - linux
            checksum:
              type: github_release
              asset: checksums.txt
              algorithm: sha256

        YAML
    end
  end

  it "concatenates with an entry written by hand into one valid registry" do
    Fixture.project(config: CONFIG) do |project|
      Crystalreleaser::Pipes::Aqua.new.run(aqua_context(project, ALL))
      ours = File.read(project.path("dist/aqua/registry.yaml"))
      by_hand = "packages:\n  - type: github_release\n    repo_owner: jbox-web\n    repo_name: other\n"
      # What build-registry.sh does: every entry after its own `packages:` line.
      merged = "packages:\n" + [by_hand, ours].join(&.split("packages:\n", 2).last)
      YAML.parse(merged)["packages"].as_a.map(&.["repo_name"].as_s).should eq(["other", "toy"])
    end
  end

  it "keeps version_constraint a string, not a boolean" do
    Fixture.project(config: CONFIG) do |project|
      Crystalreleaser::Pipes::Aqua.new.run(aqua_context(project, ALL))
      text = File.read(project.path("dist/aqua/registry.yaml"))
      YAML.parse(text)["packages"][0]["version_constraint"].as_s.should eq("true")
      text.should contain("{{trimV .Version}}")
    end
  end

  it "lists os/arch pairs when an os is not fully covered" do
    Fixture.project(config: CONFIG) do |project|
      Crystalreleaser::Pipes::Aqua.new.run(aqua_context(project, [{"linux", "amd64"}, {"linux", "arm64"}, {"darwin", "arm64"}]))
      YAML.parse(File.read(project.path("dist/aqua/registry.yaml")))["packages"][0]["supported_envs"]
        .should eq(YAML.parse("[darwin/arm64, linux]"))
    end
  end

  it "points files inside the wrapping directory" do
    Fixture.project(config: CONFIG) do |project|
      Crystalreleaser::Pipes::Aqua.new.run(aqua_context(project, ALL, wrap: true))
      YAML.parse(File.read(project.path("dist/aqua/registry.yaml")))["packages"][0]["files"]
        .should eq(YAML.parse(%([{name: toy, src: "toy_{{trimV .Version}}_{{.OS}}_{{.Arch}}/toy"}])))
    end
  end

  it "lists each alias after the binary, pointing at the binary in the archive" do
    Fixture.project(config: CONFIG) do |project|
      ctx = aqua_context(project, ALL)
      ctx.artifacts.all.select(&.type.archive?).each { |archive| archive.extra["aliases"] = "toy-manager=toy" }
      Crystalreleaser::Pipes::Aqua.new.run(ctx)

      YAML.parse(File.read(project.path("dist/aqua/registry.yaml")))["packages"][0]["files"]
        .should eq(YAML.parse("[{name: toy}, {name: toy-manager, src: toy}]"))
    end
  end

  it "points the alias inside the wrapping directory as the binary" do
    Fixture.project(config: CONFIG) do |project|
      ctx = aqua_context(project, ALL, wrap: true)
      ctx.artifacts.all.select(&.type.archive?).each { |archive| archive.extra["aliases"] = "toy-manager=toy,tm=toy" }
      Crystalreleaser::Pipes::Aqua.new.run(ctx)

      YAML.parse(File.read(project.path("dist/aqua/registry.yaml")))["packages"][0]["files"].should eq(YAML.parse(<<-YAML))
        - name: toy
          src: "toy_{{trimV .Version}}_{{.OS}}_{{.Arch}}/toy"
        - name: toy-manager
          src: "toy_{{trimV .Version}}_{{.OS}}_{{.Arch}}/toy"
        - name: tm
          src: "toy_{{trimV .Version}}_{{.OS}}_{{.Arch}}/toy"
        YAML
    end
  end

  # The archive pipe writes the pairs and the aqua pipe reads them: run both,
  # so that neither side's format is only pinned by hand.
  it "lists the aliases the archive pipe recorded, from a real run of it" do
    Fixture.project(config: CONFIG + "\narchives:\n  - id: default\n    files: []\n") do |project|
      ctx = spec_context(project, env: {"AQUA_REGISTRY_TOKEN" => "aqua-secret"})
      fake_binary(ctx, "linux", "amd64", aliases: ["toy-manager", "tm"])
      fake_binary(ctx, "darwin", "arm64", aliases: ["toy-manager", "tm"])
      Crystalreleaser::Pipes::Archive.new.run(ctx)
      Crystalreleaser::Pipes::Aqua.new.run(ctx)

      YAML.parse(File.read(project.path("dist/aqua/registry.yaml")))["packages"][0]["files"]
        .should eq(YAML.parse("[{name: toy}, {name: toy-manager, src: toy}, {name: tm, src: toy}]"))
    end
  end

  # A windows archive holds toy.exe and no aliases. aqua looks for <name>.exe
  # itself on windows (RenameFile, pkg/config/windows_ext.go): the entry
  # lists the bare name, and the aliases of the other systems, even when the
  # windows archive comes first.
  it "lists the bare names and the aliases when a windows tar.gz comes first" do
    Fixture.project(config: CONFIG + "\narchives:\n  - id: default\n    files: []\n") do |project|
      ctx = spec_context(project, env: {"AQUA_REGISTRY_TOKEN" => "aqua-secret"})
      fake_binary(ctx, "windows", "amd64", binary: "toy.exe")
      fake_binary(ctx, "linux", "amd64", aliases: ["toy-manager"])
      Crystalreleaser::Pipes::Archive.new.run(ctx)
      Crystalreleaser::Pipes::Aqua.new.run(ctx)

      package = YAML.parse(File.read(project.path("dist/aqua/registry.yaml")))["packages"][0]
      package["files"].should eq(YAML.parse("[{name: toy}, {name: toy-manager, src: toy}]"))
      package["supported_envs"].should eq(YAML.parse("[linux/amd64, windows/amd64]"))
    end
  end

  # A system archived as zip (windows, by a format override) is described
  # the way aqua's own registry does it (goreleaser's entry): the asset name
  # ends with {{.Format}}, and an override gives that system its format.
  # From a real run of the archive pipe, with its zip.
  it "describes a system archived as zip with a format override" do
    config = CONFIG + "\narchives:\n  - id: default\n    files: []\n    format_overrides:\n      - { os: windows, formats: [zip] }\n"
    Fixture.project(config: config) do |project|
      ctx = spec_context(project, env: {"AQUA_REGISTRY_TOKEN" => "aqua-secret"})
      fake_binary(ctx, "linux", "amd64")
      fake_binary(ctx, "linux", "arm64")
      fake_binary(ctx, "windows", "amd64", binary: "toy.exe")
      fake_binary(ctx, "windows", "arm64", binary: "toy.exe")
      Crystalreleaser::Pipes::Archive.new.run(ctx)
      Crystalreleaser::Pipes::Aqua.new.run(ctx)

      package = YAML.parse(File.read(project.path("dist/aqua/registry.yaml")))["packages"][0]
      package["asset"].should eq("toy_{{trimV .Version}}_{{.OS}}_{{.Arch}}.{{.Format}}")
      package["format"].should eq("tar.gz")
      package["overrides"].should eq(YAML.parse("[{goos: windows, format: zip}]"))
      package["supported_envs"].should eq(YAML.parse("[linux, windows]"))
      package["files"].should eq(YAML.parse("[{name: toy}]"))
    end
  end

  it "describes a project archived as zip everywhere without any override" do
    config = CONFIG + "\narchives:\n  - id: default\n    files: []\n    formats: [zip]\n"
    Fixture.project(config: config) do |project|
      ctx = spec_context(project, env: {"AQUA_REGISTRY_TOKEN" => "aqua-secret"})
      fake_binary(ctx, "windows", "amd64", binary: "toy.exe")
      fake_binary(ctx, "linux", "amd64")
      Crystalreleaser::Pipes::Archive.new.run(ctx)
      Crystalreleaser::Pipes::Aqua.new.run(ctx)

      package = YAML.parse(File.read(project.path("dist/aqua/registry.yaml")))["packages"][0]
      {package["asset"], package["format"]}.should eq({"toy_{{trimV .Version}}_{{.OS}}_{{.Arch}}.zip", "zip"})
      package["overrides"]?.should be_nil
      package["supported_envs"].should eq(YAML.parse("[linux/amd64, windows/amd64]"))
    end
  end

  # A system that has both takes its tar.gz: one asset per platform.
  it "prefers the tar.gz of a system archived in both formats" do
    config = CONFIG + "\narchives:\n  - id: default\n    files: []\n    formats: [tar.gz, zip]\n"
    Fixture.project(config: config) do |project|
      ctx = spec_context(project, env: {"AQUA_REGISTRY_TOKEN" => "aqua-secret"})
      fake_binary(ctx, "linux", "amd64")
      Crystalreleaser::Pipes::Archive.new.run(ctx)
      Crystalreleaser::Pipes::Aqua.new.run(ctx)

      package = YAML.parse(File.read(project.path("dist/aqua/registry.yaml")))["packages"][0]
      {package["asset"], package["format"]}.should eq({"toy_{{trimV .Version}}_{{.OS}}_{{.Arch}}.tar.gz", "tar.gz"})
      package["overrides"]?.should be_nil
    end
  end

  # A zip that does not look like the tar.gz archives (another name, another
  # folder, other binaries) cannot share their entry. It was ignored before
  # zip archives were described: it is left out, with a warning, rather than
  # failing a release that used to pass or describing files the zip lacks.
  {
    "another name"   => "    name_template: \"{{ .ProjectName }}-win-{{ .Arch }}\"\n",
    "another folder" => "    wrap_in_directory: true\n",
  }.each do |difference, setting|
    it "leaves out a zip with #{difference} than the tar.gz archives, with a warning" do
      config = CONFIG + "\narchives:\n  - id: unix\n    builds: [toy]\n    files: []\n" \
                        "  - id: win\n    builds: [toy-win]\n    files: []\n    formats: [zip]\n" + setting
      Fixture.project(config: config) do |project|
        log = IO::Memory.new
        ctx = spec_context(project, env: {"AQUA_REGISTRY_TOKEN" => "aqua-secret"}, log: log)
        fake_binary(ctx, "linux", "amd64")
        fake_binary(ctx, "windows", "amd64", build_id: "toy-win", binary: "toy.exe")
        Crystalreleaser::Pipes::Archive.new.run(ctx)
        zip = ctx.artifacts.filter(type: Crystalreleaser::Artifact::Type::Archive).find! { |archive| archive.os == "windows" }.name
        Crystalreleaser::Pipes::Aqua.new.run(ctx)

        package = YAML.parse(File.read(project.path("dist/aqua/registry.yaml")))["packages"][0]
        {package["asset"], package["format"]}.should eq({"toy_{{trimV .Version}}_{{.OS}}_{{.Arch}}.tar.gz", "tar.gz"})
        package["overrides"]?.should be_nil
        package["supported_envs"].should eq(YAML.parse("[linux/amd64]"))
        log.to_s.should contain("⚠ aqua: #{zip} is left out of the entry: its name, its folder or its binaries " \
                                "differ from toy_1.2.3-rc.1_linux_amd64.tar.gz\n")
      end
    end
  end

  # An override is for a whole system unless it names an architecture: with
  # the tar.gz of one and the zip of the other, it must name it, or aqua
  # asks for a zip that does not exist.
  it "names the architecture of an override when the system is not all in that format" do
    config = CONFIG + "\narchives:\n  - id: a\n    builds: [toy]\n    files: []\n" \
                      "  - id: b\n    builds: [toy-arm]\n    files: []\n    formats: [zip]\n"
    Fixture.project(config: config) do |project|
      ctx = spec_context(project, env: {"AQUA_REGISTRY_TOKEN" => "aqua-secret"})
      fake_binary(ctx, "linux", "amd64")
      fake_binary(ctx, "linux", "arm64", build_id: "toy-arm")
      Crystalreleaser::Pipes::Archive.new.run(ctx)
      Crystalreleaser::Pipes::Aqua.new.run(ctx)

      package = YAML.parse(File.read(project.path("dist/aqua/registry.yaml")))["packages"][0]
      package["asset"].should eq("toy_{{trimV .Version}}_{{.OS}}_{{.Arch}}.{{.Format}}")
      package["overrides"].should eq(YAML.parse("[{goos: linux, goarch: arm64, format: zip}]"))
      package["supported_envs"].should eq(YAML.parse("[linux]"))
    end
  end

  it "fails when no archive is a tar.gz or a zip" do
    config = CONFIG + "\narchives:\n  - id: default\n    formats: [binary]\n    name_template: \"{{ .ProjectName }}-{{ .Os }}-{{ .Arch }}\"\n"
    Fixture.project(config: config) do |project|
      ctx = spec_context(project, env: {"AQUA_REGISTRY_TOKEN" => "aqua-secret"})
      fake_binary(ctx, "linux", "amd64")
      Crystalreleaser::Pipes::Archive.new.run(ctx)
      expect_raises(Crystalreleaser::PackageError, "aqua: no tar.gz or zip archive to point to") do
        Crystalreleaser::Pipes::Aqua.new.run(ctx)
      end
    end
  end

  # The archive holds the link, but the entry would install a name pointing
  # at nothing aqua extracts.
  it "refuses an alias whose binary is not in the archive" do
    Fixture.project(config: CONFIG) do |project|
      ctx = aqua_context(project, ALL)
      ctx.artifacts.all.select(&.type.archive?).each { |archive| archive.extra["aliases"] = "toy-manager=toy,tm=other" }
      expect_raises(Crystalreleaser::PackageError,
        "aqua: the alias tm points at other, which is not a binary of toy_1.2.3-rc.1_linux_amd64.tar.gz") do
        Crystalreleaser::Pipes::Aqua.new.run(ctx)
      end
    end
  end

  it "pushes the registry entry when publishing" do
    Fixture.project(config: CONFIG) do |project|
      options = Crystalreleaser::Options.new
      options.publish = true
      transport = FakeTransport.new { |request| request.method == "GET" ? github_response(404) : github_response(201) }
      ctx = aqua_context(project, ALL, options)
      ctx.github_client_factory = ->(token : String) {
        Crystalreleaser::Github::Client.new(token, transport, ->(_span : Time::Span) { nil }).as(Crystalreleaser::Github::Client)
      }
      Crystalreleaser::Pipes::Aqua.new.run(ctx)
      transport.requests.should be_empty
      Crystalreleaser::Pipes::AquaPush.new.run(ctx)

      transport.calls.should eq([
        "GET https://api.github.com/repos/jbox-web/aqua-registry/contents/pkgs/jbox-web/toy/registry.yaml?ref=main",
        "PUT https://api.github.com/repos/jbox-web/aqua-registry/contents/pkgs/jbox-web/toy/registry.yaml",
      ])
      put = transport.requests.last
      put.headers["Authorization"].should eq("Bearer aqua-secret")
      body = JSON.parse(put.body)
      {body["message"], body["branch"], body["sha"]?}.should eq({"Aqua registry update for toy version v1.2.3-rc.1", "main", nil})
    end
  end

  it "refuses archive names that share no single template" do
    Fixture.project(config: CONFIG) do |project|
      ctx = aqua_context(project, [{"linux", "amd64"}])
      add(ctx, Crystalreleaser::Artifact::Type::Archive, "other-darwin-arm64.tar.gz", "darwin", "arm64")
      expect_raises(Crystalreleaser::PackageError, "aqua: the archive names do not follow one template: " \
                                                   "toy_{{trimV .Version}}_{{.OS}}_{{.Arch}}.tar.gz, other-{{.OS}}-{{.Arch}}.tar.gz") do
        Crystalreleaser::Pipes::Aqua.new.run(ctx)
      end
    end
  end
end
