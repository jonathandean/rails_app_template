run "npm create storybook@latest", abort_on_failure: true
append_to_file "Procfile.dev", "storybook: npm run storybook\n"