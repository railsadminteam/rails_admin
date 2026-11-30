Rails ships with a rich text editor, called ActionText. RailsAdmin can make use of it in two ways.

## Setting up the Rails part

Follow [the official documentation](https://edgeguides.rubyonrails.org/action_text_overview.html#installation) to configure ActionText.

```bash
$ rails action_text:install
```

```ruby
class Message < ApplicationRecord
  has_rich_text :content
end
```

RailsAdmin picks the field up as a rich text editor from there. How Trix itself reaches the page depends on `config.asset_source`, as below.

## Setting up the frontend

### `:propshaft` / `:sprockets` (default)

The bundle already includes the `@rails/actiontext` and `@rails/activestorage` glue, so attachment uploads work out of the box. Trix itself is loaded from a CDN when a `<trix-editor>` appears - to serve it statically, use `:external` below.

### `:external`

Add Trix (and its stylesheet) to the bundle you build:

`app/javascript/rails_admin.js`

```js
import "rails_admin/src/rails_admin/base";
import "trix";
```

`app/assets/stylesheets/rails_admin.scss`

```scss
@import "rails_admin/src/rails_admin/styles/base";
@import "trix/dist/trix";
```

[More here](https://github.com/railsadminteam/rails_admin/blob/master/lib/rails_admin/config/fields/types/action_text.rb)
