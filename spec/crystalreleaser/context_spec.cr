require "../spec_helper"

describe Crystalreleaser::VersionInfo do
  it "splits a release tag into its parts" do
    info = Crystalreleaser::VersionInfo.release("v1.2.3-rc.1")
    {info.tag, info.version, info.raw_version, info.major, info.minor, info.patch, info.prerelease, info.snapshot?}
      .should eq({"v1.2.3-rc.1", "1.2.3-rc.1", "1.2.3", "1", "2", "3", "rc.1", false})
  end

  it "accepts a tag without the v prefix" do
    Crystalreleaser::VersionInfo.release("2.0.0").version.should eq("2.0.0")
  end

  it "builds a snapshot version from the next patch of the last tag" do
    info = Crystalreleaser::VersionInfo.snapshot("v1.4.2", "abc1234")
    {info.tag, info.version, info.raw_version, info.patch, info.prerelease, info.snapshot?}
      .should eq({"v1.4.3-SNAPSHOT-abc1234", "1.4.3-SNAPSHOT-abc1234", "1.4.3", "3", "SNAPSHOT-abc1234", true})
  end

  it "starts snapshots at 0.0.1 when there is no tag yet" do
    Crystalreleaser::VersionInfo.snapshot(nil, "abc1234").version.should eq("0.0.1-SNAPSHOT-abc1234")
  end

  it "rejects a tag that is not semver" do
    expect_raises(Crystalreleaser::GitError, "tag 'latest' is not a semver version") do
      Crystalreleaser::VersionInfo.release("latest")
    end
  end
end

describe Crystalreleaser::Context do
  it "exposes every global template variable" do
    Fixture.project do |project|
      spec_context(project).vars.should eq({
        "ProjectName"    => "toy",
        "Version"        => "1.2.3-rc.1",
        "RawVersion"     => "1.2.3",
        "Tag"            => "v1.2.3-rc.1",
        "PreviousTag"    => "v1.2.2",
        "Major"          => "1",
        "Minor"          => "2",
        "Patch"          => "3",
        "Prerelease"     => "rc.1",
        "Commit"         => "0123456789abcdef0123456789abcdef01234567",
        "ShortCommit"    => "0123456",
        "Branch"         => "master",
        "Date"           => "2026-11-12T08:30:00Z",
        "Timestamp"      => "1794472200",
        "CrystalVersion" => "1.20.3",
        "IsSnapshot"     => "false",
      })
    end
  end

  it "adds the platform variables for a build" do
    Fixture.project do |project|
      ctx = spec_context(project)
      build = ctx.config.builds.first
      platform = Crystalreleaser::Config::Platform.new("linux", "arm64", "docker", true)
      ctx.platform_vars(build, platform).select("Os", "Arch", "Target", "Binary")
        .should eq({"Os" => "linux", "Arch" => "arm64", "Target" => "aarch64-linux-musl", "Binary" => "toy"})
    end
  end

  it "renders the build environment from env: and builds[].env:" do
    config = <<-YAML
      env:
        - GLOBAL={{ .ProjectName }}
      builds:
        - id: toy
          target: toy
          env:
            - TOY_VERSION={{ .Version }}
            - TOY_TARGET={{ .Os }}-{{ .Arch }}
      YAML
    Fixture.project(config: config) do |project|
      ctx = spec_context(project, env: {"PATH" => "/bin", "GLOBAL" => "overridden"})
      build = ctx.config.builds.first
      ctx.build_env(build, build.platforms.first).should eq({
        "PATH"        => "/bin",
        "GLOBAL"      => "toy",
        "TOY_VERSION" => "1.2.3-rc.1",
        "TOY_TARGET"  => "linux-amd64",
      })
    end
  end

  # artifacts.json travels from a split runner to the one that merges: a
  # windows runner wrote dist\toy_windows_arm64\toy.exe there, which no
  # linux or macOS merge can open. Windows reads "/" as well.
  it "stores the paths of artifacts with / whatever the system writes" do
    Crystalreleaser::Context.relative_path(Path.windows("C:\\p\\dist\\toy_windows_arm64\\toy.exe"), Path.windows("C:\\p"))
      .should eq("dist/toy_windows_arm64/toy.exe")
    Crystalreleaser::Context.relative_path(Path.posix("/p/dist/toy_linux_amd64/toy"), Path.posix("/p"))
      .should eq("dist/toy_linux_amd64/toy")
  end

  # File.expand_path writes "\\" on windows: a check against "#{dir}/" never
  # matched there, so dist/ could be archived and a split folder looked empty.
  it "tells whether a path is inside a folder, with either separator" do
    Crystalreleaser::Context.inside?(Path.windows("C:\\p\\dist\\toy.exe"), Path.windows("C:\\p\\dist")).should be_true
    Crystalreleaser::Context.inside?(Path.windows("C:\\p\\distant\\toy.exe"), Path.windows("C:\\p\\dist")).should be_false
    Crystalreleaser::Context.inside?(Path.windows("C:\\p\\dist"), Path.windows("C:\\p\\dist")).should be_false
    Crystalreleaser::Context.inside?(Path.posix("/p/dist/toy"), Path.posix("/p/dist")).should be_true
    Crystalreleaser::Context.inside?(Path.posix("/p/distant/toy"), Path.posix("/p/dist")).should be_false
  end

  # The project path inside a container, or nil when the path is not under
  # the project. On windows a path on another drive has no relative form:
  # relative_to gave it back whole, and /src/D:/out/toy went unnoticed.
  it "gives the path under the project, nil outside it, another drive included" do
    Crystalreleaser::Context.project_relative(Path.windows("C:\\p\\dist\\toy"), Path.windows("C:\\p")).should eq("dist/toy")
    Crystalreleaser::Context.project_relative(Path.windows("D:\\out\\toy"), Path.windows("C:\\p")).should be_nil
    Crystalreleaser::Context.project_relative(Path.windows("C:\\out\\toy"), Path.windows("C:\\p")).should be_nil
    Crystalreleaser::Context.project_relative(Path.posix("/p/dist/toy"), Path.posix("/p")).should eq("dist/toy")
    Crystalreleaser::Context.project_relative(Path.posix("/out/toy"), Path.posix("/p")).should be_nil
  end

  # A member name of an archive, under its dst folder: "/" whatever the
  # system, or a windows run would write completions\\toy.bash into a tar.
  it "names an archive member under its dst with /" do
    Crystalreleaser::Context.member_path("completions", Path.windows("C:\\p\\extra\\bash\\toy.bash"), Path.windows("C:\\p\\extra"))
      .should eq("completions/bash/toy.bash")
    Crystalreleaser::Context.member_path("completions", Path.posix("/p/extra/bash/toy.bash"), Path.posix("/p/extra"))
      .should eq("completions/bash/toy.bash")
  end

  it "resolves paths under the dist directory of the project" do
    Fixture.project(config: "dist: out\n") do |project|
      spec_context(project).dist_path("toy_linux_amd64", "toy")
        .should eq(File.join(project.dir, "out", "toy_linux_amd64", "toy"))
    end
  end
end
