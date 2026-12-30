// Nx Release's version actions for the rock: Nx's own (from @nx/js) assume an npm package. The version lives in
// packages/acp/package.json, which exists only to hold it; tools/pack.lua reads it from there. The current
// version comes from the latest v* tag (nx.json), so this never asks a registry, and the rock depends on nothing.
const { VersionActions } = require("nx/release");

const MANIFEST = "package.json";

class RockVersionActions extends VersionActions {
  validManifestFilenames = [MANIFEST];

  path() {
    return `${this.projectGraphNode.data.root}/${MANIFEST}`;
  }

  async readCurrentVersionFromSourceManifest(tree) {
    const manifestPath = this.path();
    if (!tree.exists(manifestPath)) return null;
    return { currentVersion: JSON.parse(tree.read(manifestPath, "utf-8")).version, manifestPath };
  }

  async readCurrentVersionFromRegistry() {
    return null;
  }

  async readCurrentVersionOfDependency() {
    return { currentVersion: null, dependencyCollection: null };
  }

  async updateProjectVersion(tree, newVersion) {
    const manifestPath = this.path();
    const manifest = JSON.parse(tree.read(manifestPath, "utf-8"));
    manifest.version = newVersion;
    tree.write(manifestPath, JSON.stringify(manifest, null, 2) + "\n");
    return [`New version ${newVersion} written to manifest: ${manifestPath}`];
  }

  async updateProjectDependencies() {
    return [];
  }
}

module.exports = RockVersionActions;
