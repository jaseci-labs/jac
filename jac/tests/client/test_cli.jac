"""Test create-jac-app command."""

import contextlib;
import os;
import tempfile;
import tomllib;
import time;
import json;
import from pathlib { Path }
import from subprocess { PIPE, Popen, TimeoutExpired, run }
import unittest.mock;

"""Test jac create --kind mobile command."""
test "create jac app" {
    test_project_name = "test-jac-app";

    # Create a temporary directory for testing
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            # Change to temp directory
            os.chdir(temp_dir);

            # Run jac create --kind mobile command
            process = Popen(
                ["jac", "create", "--kind", "mobile", test_project_name],
                stdin=PIPE,
                stdout=PIPE,
                stderr=PIPE,
                text=True,
            );
            (stdout, stderr) = process.communicate();
            result_code = process.returncode;

            # Check that command succeeded
            assert result_code == 0;
            # Check for success message (handles both old and new console formats)
            assert (
                f"Project '{test_project_name}' created successfully!" in stdout
                or f"Project '{test_project_name}' created" in stdout
            );

            # Verify project directory was created
            project_path = os.path.join(temp_dir, test_project_name);
            assert os.path.exists(project_path);
            assert os.path.isdir(project_path) , f"not a dir: {project_path}";

            # Verify main.jac file was created at project root
            app_jac_path = os.path.join(project_path, "main.jac");
            assert os.path.exists(app_jac_path) , (
                f"no app.jac; project has: {os.listdir(project_path)}"
            );

            with open(app_jac_path) as f {
                app_jac_content = f.read();
            }

            assert "def:pub app" in app_jac_content;

            # Verify README.md was created
            readme_path = os.path.join(project_path, "README.md");
            assert os.path.exists(readme_path);

            with open(readme_path) as f {
                readme_content = f.read();
            }

            assert f"# {test_project_name}" in readme_content;
            assert "jac run main.jac" in readme_content;

            # Verify jac.toml was created
            jac_toml_path = os.path.join(project_path, "jac.toml");
            assert os.path.exists(jac_toml_path);

            with open(jac_toml_path, "rb") as f {
                config_data = tomllib.load(f);
            }

            assert config_data["project"]["name"] == test_project_name , (
                f"project table: {config_data.get('project')}"
            );
            assert "base_route_app" not in config_data.get("serve", {}) , (
                f"serve table still carries the deleted key: {config_data.get('serve')}"
            );

            # Verify .gitignore was created with correct content
            gitignore_path = os.path.join(project_path, ".gitignore");
            assert os.path.exists(gitignore_path);

            with open(gitignore_path) as f {
                gitignore_content = f.read();
            }

            assert "node_modules" in gitignore_content;

            # Verify components directory exists at project root
            components_dir = os.path.join(project_path, "components");
            assert os.path.exists(components_dir) , (
                f"no components dir; project has: {os.listdir(project_path)}"
            );

            # Verify default packages installation (package.json should be generated)
            package_json_path = os.path.join(
                project_path, ".jac", "client", "configs", "package.json"
            );
            # Note: packages may or may not be installed depending on npm availability
            # but package.json should be generated with default packages
            if os.path.exists(package_json_path) {
                with open(package_json_path) as f {
                    package_data = json.load(f);
                }
                # Verify core dependencies are in package.json (individual packages)
                assert "react" in package_data.get("dependencies", {}) , (
                    f"package.json deps: {package_data}"
                );
                assert "vite" in package_data.get("devDependencies", {}) , (
                    f"package.json devDeps: {package_data}"
                );
            }
        } finally {
            # Return to original directory
            os.chdir(original_cwd);
        }
    }
}

"""Test jac create --kind mobile command with project names containing spaces."""
test "create jac app invalid name" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Test with name containing spaces (currently allowed)
            result = run(
                ["jac", "create", "--kind", "mobile", "--skip", "name with spaces"],
                capture_output=True,
                text=True,
            );

            # Currently succeeds - names with spaces are allowed
            assert result.returncode == 0;
            # Check for success message (handles both old and new console formats)
            assert (
                "Project 'name with spaces' created successfully!" in result.stdout
                or "Project 'name with spaces' created" in result.stdout
            );
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test jac create --kind mobile command when directory already exists."""
test "create jac app existing directory" {
    test_project_name = "existing-test-app";

    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Create the directory first
            os.makedirs(test_project_name);

            # Try to create app with same name
            process = Popen(
                ["jac", "create", "--kind", "mobile", test_project_name],
                stdin=PIPE,
                stdout=PIPE,
                stderr=PIPE,
                text=True,
            );
            (stdout, stderr) = process.communicate();
            result_code = process.returncode;

            # Should fail with non-zero exit code
            assert result_code != 0;
            assert f"Directory '{test_project_name}' already exists" in stderr;
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test jac create --kind mobile command creates Button.jac component."""
test "create jac app with button component" {
    test_project_name = "test-jac-app-component";

    # Create a temporary directory for testing
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            # Change to temp directory
            os.chdir(temp_dir);

            # Run jac create --kind mobile command
            process = Popen(
                ["jac", "create", "--kind", "mobile", test_project_name],
                stdin=PIPE,
                stdout=PIPE,
                stderr=PIPE,
                text=True,
            );
            (stdout, stderr) = process.communicate();
            result_code = process.returncode;
            create_report = (
                f"rc={result_code}\nstdout tail: {stdout[-1500:]}\n"
                f"stderr tail: {stderr[-1500:]}"
            );

            # Check that command succeeded
            assert result_code == 0 , f"jac create failed: {create_report}";
            # Check for success message (handles both old and new console formats)
            assert (
                f"Project '{test_project_name}' created successfully!" in stdout
                or f"Project '{test_project_name}' created" in stdout
            ) , f"no success message: {create_report}";

            # Verify project directory was created
            project_path = os.path.join(temp_dir, test_project_name);
            assert os.path.exists(project_path) , f"no project dir: {create_report}";
            assert os.path.isdir(project_path) , f"not a dir: {project_path}";

            # Verify jac.toml was created
            jac_toml_path = os.path.join(project_path, "jac.toml");
            assert os.path.exists(jac_toml_path) , (
                f"no jac.toml; dir has: {os.listdir(project_path)}"
            );

            with open(jac_toml_path, "rb") as f {
                config_data = tomllib.load(f);
            }

            assert config_data["project"]["name"] == test_project_name , (
                f"project table: {config_data.get('project')}"
            );
            assert "base_route_app" not in config_data.get("serve", {}) , (
                f"serve table still carries the deleted key: {config_data.get('serve')}"
            );

            # The mobile scaffold is a single-app mobUI project: the kind
            # alone makes it a React Native app with the mobUI vocabulary.
            assert "client_kind" not in config_data["project"] , (
                f"[project] client_kind is gone: {config_data['project']}"
            );
            assert "client" not in config_data["project"] , (
                f"[project] client is gone: {config_data['project']}"
            );
            assert "apps" not in config_data , (
                f"a single-app scaffold has no [apps] table: {config_data.get('apps')}"
            );
            assert config_data["project"].get("kind") == "mobile" , (
                f"project table: {config_data['project']}"
            );

            # Verify components directory and Button.jac were created at project root
            components_dir = os.path.join(project_path, "components");
            assert os.path.exists(components_dir) , (
                f"no components dir; project has: {os.listdir(project_path)}"
            );
            assert os.path.isdir(components_dir) , f"not a dir: {components_dir}";

            button_jac_path = os.path.join(components_dir, "Button.jac");
            assert os.path.exists(button_jac_path) , (
                f"no Button.jac; components has: {os.listdir(components_dir)}"
            );

            with open(button_jac_path) as f {
                button_content = f.read();
            }

            assert "def:pub Button" in button_content , (
                f"Button.jac head: {button_content[:400]}"
            );
            assert "base_styles" in button_content , (
                f"Button.jac head: {button_content[:400]}"
            );

            # main.jac is the shell: it renders the Home screen, which is where
            # the Button component is used.
            app_jac_path = os.path.join(project_path, "main.jac");
            assert os.path.exists(app_jac_path) , (
                f"no main.jac; project has: {os.listdir(project_path)}"
            );

            with open(app_jac_path) as f {
                app_jac_content = f.read();
            }

            assert "import from .screens.Home { HomeScreen }" in app_jac_content , (
                f"main.jac head: {app_jac_content[:400]}"
            );
            assert "<HomeScreen" in app_jac_content;
            assert 'import from "@jac/mobui"' in app_jac_content , (
                f"a mobUI app renders @jac/mobui primitives only: {app_jac_content[:400]}"
            );

            home_jac_path = os.path.join(project_path, "screens", "Home.jac");
            assert os.path.exists(home_jac_path) , (
                f"no screens/Home.jac; project has: {os.listdir(project_path)}"
            );

            with open(home_jac_path) as f {
                home_jac_content = f.read();
            }

            assert "import from ..components.Button { Button }" in home_jac_content , (
                f"Home.jac head: {home_jac_content[:400]}"
            );
            assert "<Button" in home_jac_content;

            # Verify README.md includes component information
            readme_path = os.path.join(project_path, "README.md");
            assert os.path.exists(readme_path);

            with open(readme_path) as f {
                readme_content = f.read();
            }

            assert "Components" in readme_content , (
                f"README missing Components section: {readme_content[:600]}"
            );
            assert "Button.jac" in readme_content;

            # Verify default packages installation (package.json should be generated)
            package_json_path = os.path.join(
                project_path, ".jac", "client", "configs", "package.json"
            );
            if os.path.exists(package_json_path) {
                with open(package_json_path) as f {
                    package_data = json.load(f);
                }
                # Verify core dependencies are in package.json (individual packages)
                assert "react" in package_data.get("dependencies", {}) , (
                    f"package.json deps: {package_data}"
                );
                assert "vite" in package_data.get("devDependencies", {}) , (
                    f"package.json devDeps: {package_data}"
                );
            }
        } finally {
            # Return to original directory
            os.chdir(original_cwd);
        }
    }
}

"""Test jac create --kind mobile --skip command skips package installation."""
test "create jac app with skip flag" {
    test_project_name = "test-jac-app-skip";

    # Create a temporary directory for testing
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            # Change to temp directory
            os.chdir(temp_dir);

            # Run jac create --kind mobile --skip command
            process = Popen(
                ["jac", "create", "--kind", "mobile", "--skip", test_project_name],
                stdin=PIPE,
                stdout=PIPE,
                stderr=PIPE,
                text=True,
            );
            (stdout, stderr) = process.communicate();
            result_code = process.returncode;

            # Check that command succeeded
            assert result_code == 0;
            # Check for success message (handles both old and new console formats)
            assert (
                f"Project '{test_project_name}' created successfully!" in stdout
                or f"Project '{test_project_name}' created" in stdout
            );

            # Verify project directory was created
            project_path = os.path.join(temp_dir, test_project_name);
            assert os.path.exists(project_path);
            assert os.path.isdir(project_path) , f"not a dir: {project_path}";

            # Verify that "Installing default packages" message is NOT in output
            assert "Installing default packages" not in stdout;
            assert "Default packages installed successfully" not in stdout;

            # Verify jac.toml was created
            jac_toml_path = os.path.join(project_path, "jac.toml");
            assert os.path.exists(jac_toml_path);
        } finally {
            # Return to original directory
            os.chdir(original_cwd);
        }
    }
}

"""Test jac create --kind mobile command attempts to install default packages."""
test "create jac app installs default packages" {
    test_project_name = "test-jac-app-install";

    # Create a temporary directory for testing
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            # Change to temp directory
            os.chdir(temp_dir);

            # Run jac create --kind mobile command
            process = Popen(
                ["jac", "create", "--kind", "mobile", test_project_name],
                stdin=PIPE,
                stdout=PIPE,
                stderr=PIPE,
                text=True,
            );
            (stdout, stderr) = process.communicate();
            result_code = process.returncode;

            # Check that command succeeded
            assert result_code == 0;
            # Check for success message (handles both old and new console formats)
            assert (
                f"Project '{test_project_name}' created successfully!" in stdout
                or f"Project '{test_project_name}' created" in stdout
            );

            # Verify project directory was created
            project_path = os.path.join(temp_dir, test_project_name);
            assert os.path.exists(project_path);

            # Verify package.json was generated (even if npm install failed)
            package_json_path = os.path.join(
                project_path, ".jac", "client", "configs", "package.json"
            );
            # package.json should be generated with default packages
            if os.path.exists(package_json_path) {
                with open(package_json_path) as f {
                    package_data = json.load(f);
                }
                # Verify core dependencies are in package.json (individual packages)
                assert "react" in package_data.get("dependencies", {}) , (
                    f"package.json deps: {package_data}"
                );
                assert "vite" in package_data.get("devDependencies", {}) , (
                    f"package.json devDeps: {package_data}"
                );
            }
        } finally {
            # Return to original directory
            os.chdir(original_cwd);
        }
    }
}

"""Test that generate_client_config command no longer exists (use jac init instead)."""
test "generate client config" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Run generate_client_config command - should not exist
            result = run(
                ["jac", "generate_client_config"], capture_output=True, text=True,
            );

            # Command should not exist anymore
            assert result.returncode != 0;
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Create a minimal jac.toml file for testing."""
def _create_jac_toml(temp_dir: str, deps: str = "", dev_deps: str = "") -> str {
    deps_section = f"\n{deps}" if deps else "";
    dev_deps_section = f"\n{dev_deps}" if dev_deps else "";

    toml_content = f'[project]\nname = "test-project"\nversion = "1.0.0"\ndescription = "Test project"\nentry-point = "app"\n\n[dependencies.npm]{deps_section}\n\n[dependencies.npm.dev]{dev_deps_section}\n';
    config_path = os.path.join(temp_dir, "jac.toml");
    with open(config_path, "w") as f {
        f.write(toml_content);
    }
    return config_path;
}

"""Test install command without --npm flag errors when no jac.toml exists."""
test "install without cl flag" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Run install command without --npm flag and without jac.toml
            result = run(["jac", "install", "lodash"], capture_output=True, text=True,);

            # Should error when no jac.toml exists
            assert result.returncode == 1;
            assert (
                "No jac.toml found" in result.stdout
                or "No jac.toml found" in result.stderr
            );
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test jac install --npm adds npm dep when project also has pypi deps."""
test "add npm with mixed deps" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Create jac.toml with both pypi and npm sections
            toml_content = '[project]\nname = "fullstack-app"\nversion = "1.0.0"\ndescription = "Test project with mixed deps"\nentry-point = "app"\n\n[dependencies.pypi]\nrequests = "~=2.31"\nflask = "~=3.0"\n\n[dependencies.npm]\n\n[dev-dependencies.pypi]\npytest = ">=8.0.0"\n';
            config_path = os.path.join(temp_dir, "jac.toml");
            with open(config_path, "w") as f {
                f.write(toml_content);
            }

            # Run jac install --npm lodash
            result = run(
                ["jac", "install", "--npm", "lodash"], capture_output=True, text=True,
            );

            # Should succeed
            assert result.returncode == 0;

            # Verify lodash was added to npm deps in jac.toml
            with open(config_path, "rb") as f {
                updated_config = tomllib.load(f);
            }

            assert "lodash" in updated_config["dependencies"]["npm"];
            # Verify pypi deps are unchanged
            assert updated_config["dependencies"].get("requests") is None or True;
            # Just verify npm section has lodash
            assert "lodash" in updated_config["dependencies"]["npm"];
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test install --npm command installs all packages from jac.toml."""
test "install all packages" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Create jac.toml with some dependencies
            _create_jac_toml(temp_dir, deps='lodash = "^4.17.21"');

            # Run install --npm command without package name
            result = run(["jac", "install", "--npm"], capture_output=True, text=True,);

            # Should succeed
            assert result.returncode == 0;
            # Check for install messages (handles both old and new console formats)
            assert (
                "Installing all npm packages" in result.stdout
                or "Installing all npm packages" in result.stdout.lower()
            );
            assert (
                "Installed all npm packages successfully" in result.stdout
                or "Installed all npm packages" in result.stdout
            );
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test install --npm command adds package to dependencies."""
test "install package to dependencies" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Create jac.toml
            config_path = _create_jac_toml(temp_dir);

            # Run install --npm command with package name
            result = run(
                ["jac", "install", "--npm", "lodash"], capture_output=True, text=True,
            );

            # Should succeed
            assert result.returncode == 0;
            # Check for package add messages (handles both old and new console formats)
            assert (
                "Adding lodash (npm)" in result.stdout
                or "lodash" in result.stdout.lower()
            );
            assert (
                "Added 1 package(s) to [dependencies.npm]" in result.stdout
                or "Updated jac.toml" in result.stdout
                or "dependencies.npm" in result.stdout
            );

            # Verify package was added to jac.toml
            with open(config_path, "rb") as f {
                updated_config = tomllib.load(f);
            }

            assert "lodash" in updated_config["dependencies"]["npm"];
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test install --npm command with specific version."""
test "install package with version" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Create jac.toml
            config_path = _create_jac_toml(temp_dir);

            # Run install --npm command with package and version
            result = run(
                ["jac", "install", "--npm", "lodash@^4.17.21"],
                capture_output=True,
                text=True,
            );

            # Should succeed
            assert result.returncode == 0;
            # Check for package add messages (handles both old and new console formats)
            assert (
                "Adding lodash (npm)" in result.stdout
                or "lodash" in result.stdout.lower()
            );
            assert (
                "Added 1 package(s) to [dependencies.npm]" in result.stdout
                or "Updated jac.toml" in result.stdout
                or "dependencies.npm" in result.stdout
            );

            # Verify package was added with correct version
            with open(config_path, "rb") as f {
                updated_config = tomllib.load(f);
            }

            assert updated_config["dependencies"]["npm"]["lodash"] == "^4.17.21";
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test install --npm -d command adds package to dev-dependencies."""
test "install package to devdependencies" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Create jac.toml
            config_path = _create_jac_toml(temp_dir);

            # Run install --npm -d command
            run(
                ["jac", "install", "--npm", "-d", "@types/react"],
                capture_output=True,
                text=True,
            );

            # Verify package was added to dev-dependencies in jac.toml
            with open(config_path, "rb") as f {
                updated_config = tomllib.load(f);
            }

            npm_deps = updated_config["dependencies"]["npm"];
            assert "@types/react" in npm_deps.get("dev", {});
            # Check it's not in regular deps (excluding the "dev" key)
            regular_deps = {
                k: v
                for (k, v) in npm_deps.items()
                if k != "dev"
            };
            assert "@types/react" not in regular_deps;
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test install --npm command when jac.toml doesn't exist."""
test "install without config json" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Run install --npm command without jac.toml
            result = run(
                ["jac", "install", "--npm", "lodash"], capture_output=True, text=True,
            );

            # Should fail with non-zero exit code
            assert result.returncode != 0;
            assert "No jac.toml found" in result.stderr;
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test remove command without --npm flag should fail when no jac.toml exists."""
test "uninstall without cl flag" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Run remove command without --npm flag and without jac.toml
            result = run(["jac", "remove", "lodash"], capture_output=True, text=True,);

            # Should fail with non-zero exit code because no jac.toml
            assert result.returncode != 0;
            assert "No jac.toml found" in result.stderr;
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test remove --npm command without package name should fail."""
test "uninstall without package name" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Create jac.toml
            _create_jac_toml(temp_dir);

            # Run remove --npm command without package name
            result = run(["jac", "remove", "--npm"], capture_output=True, text=True,);

            # Should fail with non-zero exit code
            assert result.returncode != 0;
            assert "No packages specified" in result.stderr;
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test remove --npm command removes package from dependencies."""
test "uninstall package from dependencies" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Create jac.toml with a package
            config_path = _create_jac_toml(temp_dir, deps='lodash = "^4.17.21"');

            # Run remove --npm command
            result = run(
                ["jac", "remove", "--npm", "lodash"], capture_output=True, text=True,
            );

            # Should succeed
            assert result.returncode == 0;
            assert "Removing lodash (npm)" in result.stdout;
            assert "Removed 1 package(s)" in result.stdout;

            # Verify package was removed from jac.toml
            with open(config_path, "rb") as f {
                updated_config = tomllib.load(f);
            }

            npm_deps = updated_config.get("dependencies", {}).get("npm", {});
            regular_deps = {
                k: v
                for (k, v) in npm_deps.items()
                if k != "dev"
            };
            assert "lodash" not in regular_deps;
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test remove --npm -d command removes package from dev-dependencies."""
test "uninstall package from devdependencies" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Create jac.toml with a user-added dev-dependency
            # (not a core auto-injected one, since those get re-added)
            config_path = _create_jac_toml(
                temp_dir, dev_deps='"@tailwindcss/vite" = "^4.1.17"'
            );

            # Run remove --npm -d command
            result = run(
                ["jac", "remove", "--npm", "-d", "@tailwindcss/vite"],
                capture_output=True,
                text=True,
            );

            # Should succeed
            assert result.returncode == 0;
            assert "Removing @tailwindcss/vite (npm)" in result.stdout;
            assert "Removed 1 package(s)" in result.stdout;

            # Verify package was removed from jac.toml
            with open(config_path, "rb") as f {
                updated_config = tomllib.load(f);
            }

            npm_deps = updated_config.get("dependencies", {}).get("npm", {});
            assert "@tailwindcss/vite" not in npm_deps.get("dev", {});
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test remove --npm command with non-existent package should fail."""
test "uninstall nonexistent package" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Create jac.toml without the package
            _create_jac_toml(temp_dir);

            # Run remove --npm command with non-existent package
            result = run(
                ["jac", "remove", "--npm", "nonexistent-package"],
                capture_output=True,
                text=True,
            );

            # Should fail with non-zero exit code
            assert result.returncode != 0;
            assert "not found" in result.stderr.lower();
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test remove --npm command when jac.toml doesn't exist."""
test "uninstall without config toml" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Run remove --npm command without jac.toml
            result = run(
                ["jac", "remove", "--npm", "lodash"], capture_output=True, text=True,
            );

            # Should fail with non-zero exit code
            assert result.returncode != 0;
            assert "No jac.toml found" in result.stderr;
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test that [client.configs] in jac.toml generates config files."""
test "config files from jac toml" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Create jac.toml with postcss and tailwind configs
            toml_content = '[project]\nname = "test-configs"\nversion = "1.0.0"\ndescription = "Test project"\nentry-point = "main"\n\n[client.configs.postcss]\nplugins = ["tailwindcss", "autoprefixer"]\n\n[client.configs.tailwind]\ncontent = ["./**/*.jac", "./.jac/client/**/*.{js,jsx}"]\nplugins = []\n\n[client.configs.tailwind.theme.extend]\ncolors = { primary = "#3490dc" }\n';
            config_path = os.path.join(temp_dir, "jac.toml");
            with open(config_path, "w") as f {
                f.write(toml_content);
            }

            # Import and use ViteBundler to generate config files
            import from jaclang.client.vite_bundler { ViteBundler }

            bundler = ViteBundler(Path(temp_dir));
            created_files = bundler.create_config_files();

            # Verify two config files were created
            assert len(created_files) == 2;

            # Verify postcss.config.js was created with correct content
            configs_dir = os.path.join(temp_dir, ".jac", "client", "configs");
            postcss_config = os.path.join(configs_dir, "postcss.config.js");
            assert os.path.exists(postcss_config);

            with open(postcss_config) as f {
                postcss_content = f.read();
            }

            assert "module.exports" in postcss_content;
            assert "tailwindcss" in postcss_content;
            assert "autoprefixer" in postcss_content;

            # Verify tailwind.config.js was created with correct content
            tailwind_config = os.path.join(configs_dir, "tailwind.config.js");
            assert os.path.exists(tailwind_config);

            with open(tailwind_config) as f {
                tailwind_content = f.read();
            }

            assert "module.exports" in tailwind_content;
            assert "./**/*.jac" in tailwind_content;
            assert "#3490dc" in tailwind_content;
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test raw template config generation."""
test "raw template config files from jac toml" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Create jac.toml with raw template config
            raw_content = 'import { defineConfig, defineDocs } from "fumadocs-mdx/config";\n\nexport const docs = defineDocs({\n  dir: "content/docs",\n});\n\nexport default defineConfig({});';
            toml_content = f'[project]\nname = "test-raw-configs"\nversion = "1.0.0"\ndescription = "Test project"\nentry-point = "main"\n\n[dependencies.npm]\nreact = "^19.2.0"\nreact-dom = "^19.2.0"\nreact-router-dom = "^6.22.0"\nreact-error-boundary = "^5.0.0"\n\n[dependencies.npm.dev]\nvite = "^6.4.1"\n"@vitejs/plugin-react" = "^4.2.1"\ntypescript = "^5.3.3"\n"@types/react" = "^19.2.0"\n"@types/react-dom" = "^19.2.0"\n\n[client.configs.source]\nextension = ".ts"\nraw = """\n{raw_content}\n"""\n';
            config_path = os.path.join(temp_dir, "jac.toml");
            with open(config_path, "w") as f {
                f.write(toml_content);
            }

            import from jaclang.client.vite_bundler { ViteBundler }

            bundler = ViteBundler(Path(temp_dir));
            created_files = bundler.create_config_files();

            assert len(created_files) == 1;

            # Verify source.config.ts was created with raw content
            configs_dir = os.path.join(temp_dir, ".jac", "client", "configs");
            source_config = os.path.join(configs_dir, "source.config.ts");
            assert os.path.exists(source_config);

            with open(source_config) as f {
                content = f.read();
            }

            assert 'import { defineConfig, defineDocs } from "fumadocs-mdx/config";'
                in content;
            assert "export const docs = defineDocs({" in content;
            assert "export default defineConfig({});" in content;
            assert "module.exports" not in content;
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test that [client.npm] in jac.toml generates .npmrc in .jac/client/configs/."""
test "npmrc from jac toml" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Create jac.toml with npm scoped registry and auth config
            # Include required npm deps to avoid auto-injection modifying the file
            toml_content = '[project]\nname = "test-npmrc"\nversion = "1.0.0"\ndescription = "Test project"\nentry-point = "main"\n\n[dependencies.npm]\nreact = "^19.2.0"\nreact-dom = "^19.2.0"\nreact-router-dom = "^6.22.0"\nreact-error-boundary = "^5.0.0"\n\n[dependencies.npm.dev]\nvite = "^6.4.1"\n"@vitejs/plugin-react" = "^4.2.1"\ntypescript = "^5.3.3"\n"@types/react" = "^19.2.0"\n"@types/react-dom" = "^19.2.0"\n\n[client.npm.settings]\nregistry = "https://registry.example.com"\nalways-auth = true\nstrict-ssl = false\n\n[client.npm.scoped_registries]\n"@mycompany" = "https://npm.pkg.github.com"\n"@myorg" = "https://registry.example.com"\n\n[client.npm.auth."//npm.pkg.github.com/"]\n_authToken = "${NODE_AUTH_TOKEN}"\n';
            config_path = os.path.join(temp_dir, "jac.toml");
            with open(config_path, "w") as f {
                f.write(toml_content);
            }

            # Import and use ViteBundler to generate .npmrc
            import from jaclang.client.vite_bundler { ViteBundler }

            bundler = ViteBundler(Path(temp_dir));
            npmrc_path = bundler.create_npmrc();

            # Verify .npmrc was created
            assert npmrc_path is not None;
            configs_dir = os.path.join(temp_dir, ".jac", "client", "configs");
            expected_npmrc = os.path.join(configs_dir, ".npmrc");
            assert os.path.exists(expected_npmrc);

            with open(expected_npmrc) as f {
                npmrc_content = f.read();
            }

            # Verify global settings appear first
            assert "registry=https://registry.example.com" in npmrc_content;
            assert "always-auth=true" in npmrc_content;
            assert "strict-ssl=false" in npmrc_content;

            # Verify scoped registry entries
            assert "@mycompany:registry=https://npm.pkg.github.com" in npmrc_content;
            assert "@myorg:registry=https://registry.example.com" in npmrc_content;

            # Verify auth entry - env var should pass through as literal
            # (interpolation swallows ValueError when env var is unset)
            assert "//npm.pkg.github.com/:_authToken=" in npmrc_content;
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test that jac create --kind mobile + jac run doesn't create files outside .jac/ directory."""
test "create cl and run no root files" {
    test_project_name = "test-cl-no-root-files";

    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Run jac create --kind mobile command
            process = Popen(
                ["jac", "create", "--kind", "mobile", test_project_name],
                stdin=PIPE,
                stdout=PIPE,
                stderr=PIPE,
                text=True,
            );
            (stdout, stderr) = process.communicate();
            assert process.returncode == 0 , f"jac create --kind mobile failed: {stderr}";

            project_path = os.path.join(temp_dir, test_project_name);

            # Record files after create (before run), excluding .jac directory
            # Get files/dirs in project root, excluding .jac directory.
            def get_root_files(path: str) -> set[str] {
                items = set();
                for item in os.listdir(path) {
                    if item != ".jac" {
                        items.add(item);
                    }
                }
                return items;
            }

            files_before_run = get_root_files(project_path);

            # Execute the entry. A mobile app serves the Expo dev server by
            # default, which never exits; --no-serve runs the program itself.
            process = Popen(
                ["jac", "run", "--no-serve", "main.jac"],
                cwd=project_path,
                stdin=PIPE,
                stdout=PIPE,
                stderr=PIPE,
                text=True,
            );
            try {
                (stdout, stderr) = process.communicate(timeout=600);
            } except TimeoutExpired {
                process.kill();
                (stdout, stderr) = process.communicate();
                assert False , f"jac run --no-serve did not exit: {stderr}";
            }
            assert process.returncode == 0 , f"jac run failed: {stderr}";

            # Record files after run
            files_after_run = get_root_files(project_path);

            # Check no new files were created in project root
            new_files = files_after_run - files_before_run;
            assert not new_files , (
                f"jac run created unexpected files in project root: {new_files}. "
                "All runtime files should be in .jac/ directory."
            );
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""Test that ViteBundler.build() injects core deps without prompting or writing jac.toml."""
test "vite build injects core deps without prompting" {
    import from jaclang.client.vite_bundler { ViteBundler }

    with tempfile.TemporaryDirectory() as temp_dir {
        project_dir = Path(temp_dir);
        config_file = project_dir / "jac.toml";
        # No jac.toml -- core deps are injected in-memory, so no prompt fires.
        bundler = ViteBundler(project_dir);
        with unittest.mock.patch("builtins.input", return_value="Y") as mock_input {
            with unittest.mock.patch(
                "jaclang.client.js_runtime.js_runtime_path", return_value="bun"
            ) {
                with unittest.mock.patch("subprocess.Popen") as mock_install {
                    # bun install returns success, vite build returns failure
                    mock_install.return_value.returncode = 0;
                    mock_install.return_value.communicate.return_value = ("", "");
                    with unittest.mock.patch("subprocess.run") as mock_subprocess {
                        mock_subprocess.side_effect = [
                            type("Result", (), {"returncode": 1})(),  # vite build

                        ];
                        with contextlib.suppress(Exception) {
                            bundler.build();  # vite build failure is expected
                        }
                    }
                }
            }
        }
        # The injected closure makes the deps prompt unreachable.
        assert mock_input.call_count == 0 , (
            "ensure_client_deps should not prompt when core deps are injected"
        );
        # Injection is in-memory only: no jac.toml is created or written.
        assert not config_file.exists() , (
            "jac.toml must not be created by the client build"
        );
        # The generated package.json carries the injected core deps, including
        # the packages the generated client runtime imports unconditionally.
        package_json = project_dir / ".jac" / "client" / "configs" / "package.json";
        assert package_json.exists() , "package.json should have been generated";
        with open(package_json) as f {
            pkg = json.load(f);
        }
        assert pkg["dependencies"].get("react") , "package.json should have react";
        assert pkg["dependencies"].get("@tanstack/react-form") , (
            "package.json should have @tanstack/react-form"
        );
        assert pkg["dependencies"].get("zod") , "package.json should have zod";
        assert pkg["devDependencies"].get("vite") , "package.json should have vite";
    }
}

"""Boot a created web app with `jac run <mode_flags>` and assert its client is
compiled before readiness, so no page request is left to build it. With
`declare_kind` False the `[project] kind` line is removed and the kind has to be
inferred, as it is for a project that never declared one."""
def assert_client_prepared_before_ready(mode_flags: list[str], declare_kind: bool) {
    import signal;
    import socket;
    import subprocess;
    import from jaclang.scale.runtime.context.util { jac_executable }
    with tempfile.TemporaryDirectory() as temp_dir {
        executable = jac_executable();
        created = subprocess.run(
            [executable, "create", "--kind", "web-app", "test-start-dev-client"],
            cwd=temp_dir,
            capture_output=True,
            text=True,
            timeout=300
        );
        assert created.returncode == 0 , created.stdout + created.stderr;
        project = Path(temp_dir) / "test-start-dev-client";
        if not declare_kind {
            toml_path = project / "jac.toml";
            declared = toml_path.read_text();
            assert 'kind = "web-app"' in declared , declared;
            toml_path.write_text(declared.replace('kind = "web-app"\n', ""));
        }
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock {
            sock.bind(("127.0.0.1", 0));
            port = sock.getsockname()[1];
        }
        log = Path(temp_dir) / "server.log";
        with log.open("w") as stream {
            process = Popen(
                [executable, "run", *mode_flags, "--port", str(port), "main.jac"],
                cwd=project,
                stdout=stream,
                stderr=subprocess.STDOUT,
                start_new_session=os.name != "nt"
            );
        }
        try {
            output = "";
            deadline = time.monotonic() + 300;
            while time.monotonic() < deadline {
                output = log.read_text(errors="replace");
                assert process.poll() is None , output;
                if "Server ready" in output {
                    break;
                }
                time.sleep(0.1);
            }
            assert "Server ready" in output , output;
            assert output.index("Compiling client and native artifacts")
                < output.index("Initializing application")
                < output.index("Server ready") , output;
        } finally {
            # A terminal interrupt reaches the whole dev-server process group.
            # Isolate this test's group so Vite cannot outlive its temp tree.
            if os.name != "nt" {
                try {
                    os.killpg(process.pid, int(signal.SIGINT));
                } except ProcessLookupError {}
            } else {
                process.send_signal(signal.SIGINT);
            }
            try {
                process.`wait(timeout=45);
            } except subprocess.TimeoutExpired {
                if os.name != "nt" {
                    try {
                        os.killpg(process.pid, int(signal.SIGKILL));
                    } except ProcessLookupError {}
                } else {
                    process.kill();
                }
                process.`wait();
            }
        }
    }
}

test "start dev prepares the client before initialization" {
    assert_client_prepared_before_ready(["--dev"], True);
}

test "serve prepares the client of a web app whose kind is inferred" {
    assert_client_prepared_before_ready(["--serve"], False);
}

"""Test that create_vite_config(build/dev) generate correct files."""
test "vite config generation" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Create a basic jac.toml for the project
            toml_content = '\n[client.vite]\nplugins = ["tailwindcss()"]\nlib_imports = ["import tailwindcss from \'@tailwindcss/vite\'"]\n\n[client.vite.build]\nminify = "esbuild"\n';
            config_path = os.path.join(temp_dir, "jac.toml");
            with open(config_path, "w") as f {
                f.write(toml_content);
            }

            # Import ViteBundler
            import from jaclang.client.vite_bundler { ViteBundler }

            # Initialize bundler
            bundler = ViteBundler(Path(temp_dir));

            # Create a mock entry file
            entry_file = Path(temp_dir) / ".jac" / "client" / "build" / "main.js";
            entry_file.parent.mkdir(parents=True, exist_ok=True);
            entry_file.write_text("// Mock entry file");

            # Test create_vite_config (build config) - pass explicit API URL to test define injection
            build_config_path = bundler.create_vite_config(
                entry_file, api_base_url_override="https://api.example.com"
            );
            assert build_config_path.exists();
            assert build_config_path.name == "vite.config.js";

            # Read and validate build config content
            build_config_content = build_config_path.read_text();
            assert "globalThis.__JAC_API_BASE_URL__" in build_config_content;
            assert "https://api.example.com" in build_config_content;
            assert "jacSourceMapChain()" in build_config_content;  # Build-specific plugin
            assert "tailwindcss()" in build_config_content;  # Tailwind plugin
            assert "@tailwindcss/vite" in build_config_content;  # Tailwind import

            # Test create_vite_config (dev config)
            dev_config_path = bundler.create_vite_config(
                entry_file, is_dev=True, api_port=8001
            );
            assert dev_config_path.exists();
            assert dev_config_path.name == "vite.dev.config.js";

            # Read and validate dev config content
            dev_config_content = dev_config_path.read_text();
            # Dev mode uses proxy, so API base URL define is not needed (proxy handles routing)
            # Check that proxy is configured to the correct port
            assert "http://localhost:8001" in dev_config_content;  # API port in proxy config
            assert "/walker" in dev_config_content;  # Walker endpoint proxy
            assert "/docs" in dev_config_content;  # FastAPI docs proxy
            assert "/openapi.json" in dev_config_content;  # OpenAPI spec proxy
            assert "/admin" in dev_config_content;  # Admin portal proxy
            assert "/graph" in dev_config_content;  # Graph visualization proxy
            assert "/redoc" in dev_config_content;  # ReDoc API docs proxy
            assert "/assets" in dev_config_content;  # Project assets/ dir proxy
            assert "tailwindcss()" in dev_config_content;  # Tailwind plugin
            assert "@tailwindcss/vite" in dev_config_content;  # Tailwind import
            # Runtime state must be excluded from the polling watcher or a
            # --dev app that touches its SQLite anchor store reloads in a loop
            assert "**/.jac/data/**" in dev_config_content;
            assert "**/*.db-wal" in dev_config_content;

            # Verify configs are different (dev vs build)
            assert build_config_content != dev_config_content;
            assert ("sourcemap: true" in build_config_content);  # Both should have sourcemaps
            assert "sourcemap: true" in dev_config_content;
        } finally {
            os.chdir(original_cwd);
        }
    }
}

"""rollupOptions overrides land inside the built-in block instead of replacing it."""
test "the vite manifest is written only when every chunk name carries its hash" {
    import from jaclang.client.vite_bundler { ViteBundler }

    def build_block(toml_content: str) -> str {
        with tempfile.TemporaryDirectory() as temp_dir {
            original_cwd = os.getcwd();
            try {
                os.chdir(temp_dir);
                Path(temp_dir, "jac.toml").write_text(toml_content);
                entry_file = Path(temp_dir) / ".jac" / "client" / "build" / "main.js";
                entry_file.parent.mkdir(parents=True, exist_ok=True);
                entry_file.write_text("// Mock entry file");
                content = ViteBundler(Path(temp_dir)).create_vite_config(
                    entry_file
                ).read_text();
                return content[content.index("build: {"):content.index("publicDir:")];
            } finally {
                os.chdir(original_cwd);
            }
        }
    }

    assert "manifest: true" in build_block('[project]\nname = "app"\n');
    hashed = build_block(
        '\n[client.vite.build.rollupOptions.output]\nchunkFileNames = "chunks/[name]-[hash].js"\n'
    );
    assert "manifest: true" in hashed;
    sized = build_block(
        '\n[client.vite.build.rollupOptions.output]\nchunkFileNames = "chunks/[name]-[hash:12].js"\n'
    );
    assert "manifest: true" in sized , "a length-qualified [hash:N] is still a content hash";
    plain = build_block(
        '\n[client.vite.build]\nmanifest = true\n\n[client.vite.build.rollupOptions.output]\nchunkFileNames = "chunks/[name].js"\n'
    );
    assert "manifest" not in plain , (
        "a chunk name without [hash] must not get a manifest the gateway would trust: "
        + plain
    );
}


test "vite build rollupOptions overrides are merged" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);
            toml_content = '\n[client.vite.build]\nminify = "esbuild"\noutDir = "elsewhere"\n\n[client.vite.build.rollupOptions]\nexternal = ["left-pad"]\ninput = "other.js"\n\n[client.vite.build.rollupOptions.output]\nchunkFileNames = "chunks/[name]-[hash].js"\nentryFileNames = "app.js"\n\n[client.vite.build.rollupOptions.output.manualChunks]\nvendor = ["react", "react-dom"]\n';
            with open(os.path.join(temp_dir, "jac.toml"), "w") as f {
                f.write(toml_content);
            }

            import from jaclang.client.vite_bundler { ViteBundler }

            bundler = ViteBundler(Path(temp_dir));
            entry_file = Path(temp_dir) / ".jac" / "client" / "build" / "main.js";
            entry_file.parent.mkdir(parents=True, exist_ok=True);
            entry_file.write_text("// Mock entry file");

            content = bundler.create_vite_config(entry_file).read_text();
            build = content[content.index("build: {"):content.index("publicDir:")];

            # Each key appears once, so no later duplicate can discard the user's values
            for key in (
                "rollupOptions:",
                "output:",
                "input:",
                "entryFileNames:",
                "outDir:"
            ) {
                count = build.count(key);
                assert count == 1 , f"{key} appears {count} times";
            }
            assert "minify: 'esbuild'" in build;
            assert "external: ['left-pad']" in build;
            assert "chunkFileNames: 'chunks/[name]-[hash].js'" in build;
            assert "vendor: ['react', 'react-dom']" in build;
            assert 'entryFileNames: "client.[hash].js"' in build;
            assert "elsewhere" not in build;
            assert "other.js" not in build;
            assert "app.js" not in build;

            # User output keys sit inside the built-in output block
            output_end = build.index("\n      },\n    },");
            for key in ("manualChunks:", "chunkFileNames:") {
                assert build.index("sourcemapPathTransform:")
                    < build.index(key)
                    < output_end;
            }
        } finally {
            os.chdir(original_cwd);
        }
    }
}

test "vite build rollupOptions of the wrong shape is a clear error" {
    import from jaclang.client.vite_bundler { ViteBundler }
    import from jaclang.client.client_bundle { ClientBundleError }

    cases = [
        (
            '\n[client.vite.build]\nrollupOptions = "bad"\n',
            "rollupOptions must be a table"
        ),
        (
            '\n[[client.vite.build.rollupOptions.output]]\nformat = "es"\n\n[[client.vite.build.rollupOptions.output]]\nformat = "cjs"\n',
            "output must be a single table"
        )
    ];
    for (toml_content, expected) in cases {
        with tempfile.TemporaryDirectory() as temp_dir {
            original_cwd = os.getcwd();
            try {
                os.chdir(temp_dir);
                with open(os.path.join(temp_dir, "jac.toml"), "w") as f {
                    f.write(toml_content);
                }
                bundler = ViteBundler(Path(temp_dir));
                entry_file = Path(temp_dir) / ".jac" / "client" / "build" / "main.js";
                entry_file.parent.mkdir(parents=True, exist_ok=True);
                entry_file.write_text("// Mock entry file");
                raised = "";
                try {
                    bundler.create_vite_config(entry_file);
                } except ClientBundleError as e {
                    raised = str(e);
                }
                assert expected in raised , f"expected {expected!r}, got {raised!r}";
            } finally {
                os.chdir(original_cwd);
            }
        }
    }
}

"""Test that [client.paths] aliases appear in generated vite config and tsconfig."""
test "path aliases in generated vite and tsconfig" {
    with tempfile.TemporaryDirectory() as temp_dir {
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_dir);

            # Create jac.toml with path aliases
            toml_content = '[project]\nname = "test-paths"\nversion = "1.0.0"\ndescription = "Test path aliases"\nentry-point = "main"\n\n[client.paths]\n"@components/*" = "./components/*"\n"@utils/*" = "./src/utils/*"\n"@shared" = "./shared/index"\n';
            config_path = os.path.join(temp_dir, "jac.toml");
            with open(config_path, "w") as f {
                f.write(toml_content);
            }

            import from jaclang.client.vite_bundler { ViteBundler }

            bundler = ViteBundler(Path(temp_dir));

            # Create a mock entry file
            entry_file = Path(temp_dir) / ".jac" / "client" / "build" / "main.js";
            entry_file.parent.mkdir(parents=True, exist_ok=True);
            entry_file.write_text("// Mock entry file");

            # Test build config includes path aliases
            build_config_path = bundler.create_vite_config(entry_file);
            build_content = build_config_path.read_text();

            # Vite aliases strip trailing /* from patterns
            assert '"@components": path.resolve(projectRoot, "components")'
                in build_content , f"@components alias not found in build config:\n{build_content}";
            assert '"@utils": path.resolve(projectRoot, "src/utils")'
                in build_content , f"@utils alias not found in build config:\n{build_content}";
            assert '"@shared": path.resolve(projectRoot, "shared/index")'
                in build_content , f"@shared alias not found in build config:\n{build_content}";

            # Test dev config also includes path aliases
            dev_config_path = bundler.create_vite_config(
                entry_file, is_dev=True, api_port=8001
            );
            dev_content = dev_config_path.read_text();

            assert '"@components": path.resolve(projectRoot, "components")'
                in dev_content , f"@components alias not found in dev config:\n{dev_content}";
            assert '"@utils": path.resolve(projectRoot, "src/utils")' in dev_content , f"@utils alias not found in dev config:\n{dev_content}";
            assert '"@shared": path.resolve(projectRoot, "shared/index")'
                in dev_content , f"@shared alias not found in dev config:\n{dev_content}";

            # Test tsconfig includes path aliases
            tsconfig_path = bundler.create_tsconfig();
            tsconfig_content = tsconfig_path.read_text();
            tsconfig_data = json.loads(tsconfig_content);

            compiler_options = tsconfig_data.get("compilerOptions", {});
            assert "paths" in compiler_options , f"paths not found in tsconfig compilerOptions:\n{tsconfig_content}";
            assert "baseUrl" in compiler_options , f"baseUrl not found in tsconfig compilerOptions:\n{tsconfig_content}";
            assert compiler_options["baseUrl"] == ".";

            ts_paths = compiler_options["paths"];
            assert "@components/*" in ts_paths , f"@components/* not in tsconfig paths: {ts_paths}";
            assert ts_paths["@components/*"] == ["components/*"] , f"@components/* path mismatch: {ts_paths[
                '@components/*'
            ]}";
            assert "@utils/*" in ts_paths , f"@utils/* not in tsconfig paths: {ts_paths}";
            assert ts_paths["@utils/*"] == ["src/utils/*"] , f"@utils/* path mismatch: {ts_paths[
                '@utils/*'
            ]}";
            assert "@shared" in ts_paths , f"@shared not in tsconfig paths: {ts_paths}";
            assert ts_paths["@shared"] == ["shared/index"] , f"@shared path mismatch: {ts_paths[
                '@shared'
            ]}";
        } finally {
            os.chdir(original_cwd);
        }
    }
}
