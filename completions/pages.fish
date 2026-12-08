complete -c pages -f
complete -c pages -n __fish_use_subcommand -a deploy -d "Upload a folder or HTML file"
complete -c pages -n __fish_use_subcommand -a release -d "Copy the preview to live"
complete -c pages -n __fish_use_subcommand -a "list ls" -d "List internal and public sites"
complete -c pages -n __fish_use_subcommand -a rotate -d "New preview id, the old URL stops working"
complete -c pages -n __fish_use_subcommand -a remove -d "Delete a site and its preview"
complete -c pages -n __fish_use_subcommand -a requests -d "Show open access requests"
complete -c pages -n __fish_use_subcommand -a approve -d "Add a person to pages-users.nix"
complete -c pages -n __fish_use_subcommand -a reject -d "Delete an access request"
complete -c pages -n __fish_use_subcommand -l version -d "Print the version"
complete -c pages -n "__fish_seen_subcommand_from deploy release rotate remove" -l public -d "Public site instead of internal"
complete -c pages -n "__fish_seen_subcommand_from deploy" -l staging -d "Upload to the secret preview"
complete -c pages -n "__fish_seen_subcommand_from deploy rotate" -l named -d "Use the site name as preview id"
complete -c pages -n "__fish_seen_subcommand_from deploy" -F
