from django.urls import path

from dictionary import google_auth

# Logging in is Sign in with Google, and the server keeps no user data (dictionary/google_auth.py).
# Staff log in through the admin site.
urlpatterns = [
    path("login/", google_auth.login_page, name="login"),
    path("signup/", google_auth.login_page, name="signup"),
]
