import Testing
@testable import BentoCore

@Suite("AudioFileFilter")
struct AudioFileFilterTests {

    @Test(arguments: [
        "track.mp3", "song.m4a", "audio.aac", "sample.wav",
        "beat.aif", "beat.aiff", "record.flac", "voice.caf",
        "UPPER.MP3", "mixed.FlAc"
    ])
    func acceptsSupportedAudioFileNames(_ name: String) {
        #expect(AudioFileFilter.isSupportedAudioFile(name), "expected accept: \(name)")
    }

    @Test(arguments: [
        "cover.jpg", "artwork.png", "booklet.pdf", "notes.txt",
        "readme.md", "track.unknown", "noextension"
    ])
    func rejectsImagesDocumentsAndUnknownExtensions(_ name: String) {
        #expect(!AudioFileFilter.isSupportedAudioFile(name), "expected reject: \(name)")
    }

    @Test(arguments: [
        ".DS_Store", "._track.wav",       // AppleDouble sidecar
        ".hidden.mp3",                    // hidden tag-file
        "~$song.mp3"                      // Windows-style temp file
    ])
    func rejectsHiddenFilesAndMacOSArtifacts(_ name: String) {
        #expect(!AudioFileFilter.isSupportedAudioFile(name), "expected reject: \(name)")
    }

    @Test(arguments: [
        "track.ogg", "track.wma", "track.dsf", "track.mka"
    ])
    func rejectsFormatsWithoutNativeDecoders(_ name: String) {
        #expect(!AudioFileFilter.isSupportedAudioFile(name), "expected reject: \(name)")
    }
}
