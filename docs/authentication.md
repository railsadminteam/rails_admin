You can (each is optional) provide 2 things:

1. An `authenticate_with` block that will trigger your authentication logic before any action in RailsAdmin.
2. A `current_user_method` block that will yield a user model (for UI purposes)

If your application responds to a route helper named `logout_path` then Rails Admin will add a "Log out" button to the top-right corner of your app. _[Needs expansion: There's also a Devise integration but I don't know how Devise works. See [#1386](https://github.com/sferik/rails_admin/issues/1386) for details.]_

When Devise is loaded, the "Log out" button points to the Devise session of the current user instead. If RailsAdmin is authenticated by something else, or you want the button to go somewhere else, set the path yourself:

```ruby
RailsAdmin.config do |config|
  config.logout_path = proc { main_app.logout_path }
  config.logout_method = :post # defaults to :delete
end
```

`logout_path` takes a string or a proc. The proc is evaluated in the view, so call your application's route helpers through `main_app`.

Popular authentication gems examples:

- [Devise](devise.md)
- [Sorcery](sorcery.md)
- [Manually](manually.md)
