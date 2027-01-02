package me.jappie.hatter;

import androidx.core.content.FileProvider;

/**
 * Lets other apps read the files that the app shows them, and lets the camera
 * app write the picture that we asked for. Apps need to declare this in the
 * manifest. The authority is the package name and ".files". The meta-data names
 * hatter_files.xml. Don't export the provider, but let it grant URI permissions.
 */
public final class HatterFileProvider extends FileProvider {}
