/*****************************************************************************\
     Snes9x - Portable Super Nintendo Entertainment System (TM) emulator.
                This file is licensed under the Snes9x License.
   For further information, consult the LICENSE file in the root directory.
\*****************************************************************************/

#include "snes9x.h"
#include "memmap.h"
#include "display.h"
#include "msu1.h"
#include "apu/resampler.h"
#include "apu/bapu/dsp/blargg_endian.h"
#include <fstream>
#include <sys/stat.h>

STREAM dataStream = NULL;
STREAM audioStream = NULL;
uint32 audioLoopPos;
size_t partial_frames;
// Snes9x PS5 2.13: the track the open audio file is (-1: none), so a quick load can tell it's still the right one
static int audioTrack = -1;
// Snes9x PS5 2.13: run-ahead's frames (shown, then thrown away) leave the MSU-1 track alone
bool8 S9xMSU1AheadFrames = FALSE;
// Snes9x PS5 2.13: a file of this game came from a .msu1 pack (a zip): moving back in it means reading it again from its
// start, so run-ahead and rewind leave such a game alone
static bool packUsed = false;
// Snes9x PS5 2.13: a track whose file didn't open (missing, or not an MSU-1 track): not tried again by a quick load
static int failedTrack = -1;

// Sample buffer
static Resampler *msu_resampler = NULL;

#ifdef UNZIP_SUPPORT
static int unzFindExtension(unzFile &file, const char *ext, bool restart = TRUE, bool print = TRUE, bool allowExact = FALSE)
{
    unz_file_info	info;
    int				port, l = strlen(ext), e = allowExact ? 0 : 1;

    if (restart)
        port = unzGoToFirstFile(file);
    else
        port = unzGoToNextFile(file);

    while (port == UNZ_OK)
    {
        int		len;
        char	name[132];

        unzGetCurrentFileInfo(file, &info, name, 128, NULL, 0, NULL, 0);
        len = strlen(name);

        if (len >= l + e && strcasecmp(name + len - l, ext) == 0 && unzOpenCurrentFile(file) == UNZ_OK)
        {
            if (print)
                printf("Using msu file %s", name);

            return (port);
        }

        port = unzGoToNextFile(file);
    }

    return (port);
}
#endif

STREAM S9xMSU1OpenFile(const char *msu_ext, bool skip_unpacked)
{
    auto filename = S9xGetFilename(msu_ext, ROMFILENAME_DIR);
	STREAM file = 0;

	if (!skip_unpacked)
	{
		file = OPEN_STREAM(filename.c_str(), "rb");
		if (file)
			printf("Using msu file %s.\n", filename.c_str());
	}

#ifdef UNZIP_SUPPORT
    // look for msu1 pack file in the rom or patch dir if msu data file not found in rom dir
    if (!file)
    {
        auto zip_filename = S9xGetFilename(".msu1", ROMFILENAME_DIR);
		unzFile	unzFile = unzOpen(zip_filename.c_str());

		if (!unzFile)
		{
			zip_filename = S9xGetFilename(".msu1", PATCH_DIR);
			unzFile = unzOpen(zip_filename.c_str());
		}

        if (unzFile)
        {
            int	port = unzFindExtension(unzFile, msu_ext, true, true, true);
            if (port == UNZ_OK)
            {
                file = new unzStream(unzFile);
                packUsed = true;
            }
            else
                unzClose(unzFile);
        }
    }
#endif

    return file;
}

static void AudioClose()
{
	if (audioStream)
	{
		CLOSE_STREAM(audioStream);
		audioStream = NULL;
	}
	audioTrack = -1;
}

static bool AudioOpen()
{
	MSU1.MSU1_STATUS |= AudioError;

	AudioClose();

	std::string extension = "-" + std::to_string(MSU1.MSU1_CURRENT_TRACK) + ".pcm";

    audioStream = S9xMSU1OpenFile(extension.c_str());
	if (audioStream)
	{
		// Snes9x PS5 2.13: a file with a bad header is closed (left open, a load could leave it to a play command)
		if (GETC_STREAM(audioStream) != 'M' || GETC_STREAM(audioStream) != 'S' || GETC_STREAM(audioStream) != 'U' ||
			GETC_STREAM(audioStream) != '1')
		{
			AudioClose();
			return false;
		}

        READ_STREAM((char *)&audioLoopPos, 4, audioStream);
		audioLoopPos = GET_LE32(&audioLoopPos);
		audioLoopPos <<= 2;
		audioLoopPos += 8;

        MSU1.MSU1_AUDIO_POS = 8;

		MSU1.MSU1_STATUS &= ~AudioError;
		audioTrack = MSU1.MSU1_CURRENT_TRACK;
		failedTrack = -1;
		return true;
	}

	return false;
}

static void DataClose()
{
	if (dataStream)
	{
		CLOSE_STREAM(dataStream);
		dataStream = NULL;
	}
}

static bool DataOpen()
{
	DataClose();

    dataStream = S9xMSU1OpenFile(".msu");

	if(!dataStream)
		dataStream = S9xMSU1OpenFile("msu1.rom");

	return dataStream != NULL;
}

void S9xResetMSU(void)
{
	MSU1.MSU1_STATUS		= 0;
	MSU1.MSU1_DATA_SEEK		= 0;
	MSU1.MSU1_DATA_POS		= 0;
	MSU1.MSU1_TRACK_SEEK	= 0;
	MSU1.MSU1_CURRENT_TRACK = 0;
	MSU1.MSU1_RESUME_TRACK	= 0;
	MSU1.MSU1_VOLUME		= 0;
	MSU1.MSU1_CONTROL		= 0;
	MSU1.MSU1_AUDIO_POS		= 0;
	MSU1.MSU1_RESUME_POS	= 0;

	if (msu_resampler)
		msu_resampler->clear();

	partial_frames = 0;

	DataClose();

	AudioClose();
	failedTrack = -1; // Snes9x PS5 2.13: a file that didn't open is tried again after a reset (or a full load)

	Settings.MSU1 = S9xMSU1ROMExists();
}

void S9xMSU1Init(void)
{
	DataOpen();
}

bool S9xMSU1PackUsed(void)
{
	return packUsed;
}

void S9xMSU1ForgetPack(void)
{
	packUsed = false;
	failedTrack = -1;
}

void S9xMSU1DeInit(void)
{
	DataClose();
	AudioClose();
}

bool S9xMSU1ROMExists(void)
{
    STREAM s = S9xMSU1OpenFile(".msu");
	if (s)
	{
		CLOSE_STREAM(s);
		return true;
	}
#ifdef UNZIP_SUPPORT

	if (splitpath(Memory.ROMFilename).ext_is(".msu1"))
		return true;

	unzFile unzFile = unzOpen(S9xGetFilename(".msu1", ROMFILENAME_DIR).c_str());

	if(!unzFile)
		unzFile = unzOpen(S9xGetFilename(".msu1", PATCH_DIR).c_str());

	if (unzFile)
	{
		unzClose(unzFile);
		return true;
	}
#endif
    return false;
}

void S9xMSU1Generate(size_t sample_count)
{
	// Snes9x PS5 2.13: no sample read in a frame run ahead (not heard; the state, the file's place in the track included,
	// comes back after it, so reading would only mean moving the file back every frame)
	if (S9xMSU1AheadFrames)
		return;

	partial_frames += 4410 * (sample_count / 2);

	while (partial_frames >= 3204)
	{
		if (MSU1.MSU1_STATUS & AudioPlaying && audioStream)
		{
			int32 sample;
			int16* left = (int16*)&sample;
			int16* right = left + 1;

			int bytes_read = READ_STREAM((char *)&sample, 4, audioStream);
			if (bytes_read == 4)
			{
				*left = ((int32)(int16)GET_LE16(left) * MSU1.MSU1_VOLUME / 255);
				*right = ((int32)(int16)GET_LE16(right) * MSU1.MSU1_VOLUME / 255);

				msu_resampler->push_sample(*left, *right);
				MSU1.MSU1_AUDIO_POS += 4;
				partial_frames -= 3204;
			}
			else
			if (bytes_read >= 0)
			{
				if (MSU1.MSU1_STATUS & AudioRepeating)
				{
					if (audioLoopPos >= 8 && audioLoopPos < MSU1.MSU1_AUDIO_POS) // (Snes9x PS5 2.13: not inside the header)
					{
						MSU1.MSU1_AUDIO_POS = audioLoopPos;
					}
					else // if the loop point is invalid, revert to start
					{
						MSU1.MSU1_AUDIO_POS = 8;
					}
					REVERT_STREAM(audioStream, MSU1.MSU1_AUDIO_POS, 0);
				}
				else
				{
					MSU1.MSU1_STATUS &= ~(AudioPlaying | AudioRepeating);
					// Snes9x PS5 2.13: the place kept with the file's (it stayed at the end: a load, which moves the file
					// to MSU1_AUDIO_POS, then played the track from there instead of from its start)
					MSU1.MSU1_AUDIO_POS = 8;
					REVERT_STREAM(audioStream, 8, 0);
				}
			}
			else
			{
				MSU1.MSU1_STATUS &= ~(AudioPlaying | AudioRepeating);
			}
		}
		else
		{
			MSU1.MSU1_STATUS &= ~(AudioPlaying | AudioRepeating);
			partial_frames -= 3204;
			msu_resampler->push_sample(0, 0);
		}
	}
}


uint8 S9xMSU1ReadPort(uint8 port)
{
	switch (port)
	{
	case 0:
		return MSU1.MSU1_STATUS | MSU1_REVISION;
	case 1:
    {
        if (MSU1.MSU1_STATUS & DataBusy)
            return 0;
        if (!dataStream)
            return 0;
        int data = GETC_STREAM(dataStream);
        if (data >= 0)
        {
            MSU1.MSU1_DATA_POS++;
            return data;
        }
        return 0;
    }
	case 2:
		return 'S';
	case 3:
		return '-';
	case 4:
		return 'M';
	case 5:
		return 'S';
	case 6:
		return 'U';
	case 7:
		return '1';
	}

	return 0;
}


void S9xMSU1WritePort(uint8 port, uint8 byte)
{
	switch (port)
	{
	case 0:
		MSU1.MSU1_DATA_SEEK &= 0xFFFFFF00;
		MSU1.MSU1_DATA_SEEK |= byte << 0;
		break;
	case 1:
		MSU1.MSU1_DATA_SEEK &= 0xFFFF00FF;
		MSU1.MSU1_DATA_SEEK |= byte << 8;
		break;
	case 2:
		MSU1.MSU1_DATA_SEEK &= 0xFF00FFFF;
		MSU1.MSU1_DATA_SEEK |= byte << 16;
		break;
	case 3:
		MSU1.MSU1_DATA_SEEK &= 0x00FFFFFF;
		MSU1.MSU1_DATA_SEEK |= byte << 24;
		MSU1.MSU1_DATA_POS = MSU1.MSU1_DATA_SEEK;
        if (dataStream)
        {
            REVERT_STREAM(dataStream, MSU1.MSU1_DATA_POS, 0);
        }
		break;
	case 4:
		MSU1.MSU1_TRACK_SEEK &= 0xFF00;
		MSU1.MSU1_TRACK_SEEK |= byte;
		break;
	case 5:
		MSU1.MSU1_TRACK_SEEK &= 0x00FF;
		MSU1.MSU1_TRACK_SEEK |= (byte << 8);
		MSU1.MSU1_CURRENT_TRACK = MSU1.MSU1_TRACK_SEEK;
		failedTrack = -1; // Snes9x PS5 2.13: the game picks a track: a file that didn't open before is tried again

		MSU1.MSU1_STATUS &= ~AudioPlaying;
		MSU1.MSU1_STATUS &= ~AudioRepeating;

		if (AudioOpen())
		{
			if (MSU1.MSU1_CURRENT_TRACK == MSU1.MSU1_RESUME_TRACK)
			{
				MSU1.MSU1_AUDIO_POS = MSU1.MSU1_RESUME_POS;
				MSU1.MSU1_RESUME_POS = 0;
				MSU1.MSU1_RESUME_TRACK = ~0;
			}
			else
			{
				MSU1.MSU1_AUDIO_POS = 8;
			}
			// Snes9x PS5 2.13: never inside the file's 8-byte header (the first pick after a reset took the "resume"
			// branch for track 0, at 0: the header played as sound, and a load took the track for one never picked)
			if (MSU1.MSU1_AUDIO_POS < 8)
				MSU1.MSU1_AUDIO_POS = 8;

            REVERT_STREAM(audioStream, MSU1.MSU1_AUDIO_POS, 0);
		}
		break;
	case 6:
		MSU1.MSU1_VOLUME = byte;
		break;
	case 7:
		if (MSU1.MSU1_STATUS & (AudioBusy | AudioError))
			break;

		MSU1.MSU1_STATUS = (MSU1.MSU1_STATUS & ~0x30) | ((byte & 0x03) << 4);

		if ((byte & (Play | Resume)) == Resume)
		{
			MSU1.MSU1_RESUME_TRACK = MSU1.MSU1_CURRENT_TRACK;
			MSU1.MSU1_RESUME_POS = MSU1.MSU1_AUDIO_POS;
		}
		break;
	}
}

size_t S9xMSU1Samples(void)
{
	return msu_resampler->space_filled();
}

void S9xMSU1SetOutput(Resampler *resampler)
{
	msu_resampler = resampler;
}

// Snes9x PS5 2.13: the audio part of a load: the state's track opened again, at its place
static void ReopenAudio(void)
{
	uint32 savedPosition = MSU1.MSU1_AUDIO_POS;

	if (AudioOpen())
	{
		REVERT_STREAM(audioStream, 4, 0);
		READ_STREAM((char *)&audioLoopPos, 4, audioStream);
		audioLoopPos = GET_LE32(&audioLoopPos);
		audioLoopPos <<= 2;
		audioLoopPos += 8;

		MSU1.MSU1_AUDIO_POS = savedPosition;
		REVERT_STREAM(audioStream, MSU1.MSU1_AUDIO_POS, 0);
	}
	else
	{
		MSU1.MSU1_STATUS &= ~(AudioPlaying | AudioRepeating);
		MSU1.MSU1_STATUS |= AudioError;
	}
}

// Snes9x PS5 2.13: the state's track, picked but not playing, open again at its place with the state's flags (a play
// command alone plays it, as it would have); a file that doesn't open isn't tried again by every quick load
static void ReopenStopped(void)
{
	const uint8 status = MSU1.MSU1_STATUS;
	const uint32 pos = MSU1.MSU1_AUDIO_POS;
	if (AudioOpen())
		REVERT_STREAM(audioStream, pos, 0);
	else
		failedTrack = MSU1.MSU1_CURRENT_TRACK;
	MSU1.MSU1_STATUS = status;
	MSU1.MSU1_AUDIO_POS = pos;
}

// Snes9x PS5 2.13: a track picked in the state (its place is set when its file opens) whose file opened
static bool PickedTrack(void)
{
	return MSU1.MSU1_AUDIO_POS != 0 && !(MSU1.MSU1_STATUS & AudioError);
}

void S9xMSU1PostLoadState(void)
{
	// Snes9x PS5 2.13: a quick load (run-ahead's, every frame; netplay's rollback) moves the open files back to the state's
	// places instead of opening them again (slow on a network share, and read again from the start in a .msu1 pack), and
	// leaves the sample buffer to the frontend (run-ahead puts it back as it was; netplay's frames run again aren't heard).
	// A file not open, or another track than the state's, goes the full way. Both ways leave the same file open (netplay
	// loads a state the full way at the start of a session and the quick way to run frames again: two consoles must
	// play the same).
	if (Settings.FastSavestates)
	{
		if (dataStream && dataStream->pos() != MSU1.MSU1_DATA_POS) // none open: the game has no data file (opened at load)
			REVERT_STREAM(dataStream, MSU1.MSU1_DATA_POS, 0);

		if (MSU1.MSU1_STATUS & AudioPlaying)
		{
			if (audioStream && audioTrack == int(MSU1.MSU1_CURRENT_TRACK))
			{
				if (audioStream->pos() != MSU1.MSU1_AUDIO_POS)
					REVERT_STREAM(audioStream, MSU1.MSU1_AUDIO_POS, 0);
			}
			else
				ReopenAudio();
		}
		else if (!PickedTrack())
		{
			// not playing, and no track picked in the state (or its file didn't open): none open, as a full load leaves
			// it (one picked in a frame run ahead, or a netplay guess, closed)
			if (audioStream)
				AudioClose();
		}
		else if (audioTrack != int(MSU1.MSU1_CURRENT_TRACK) && int(MSU1.MSU1_CURRENT_TRACK) != failedTrack)
			ReopenStopped(); // not playing, another track than the state's open, or none
		else if (audioStream && audioTrack == int(MSU1.MSU1_CURRENT_TRACK) && audioStream->pos() != MSU1.MSU1_AUDIO_POS)
			REVERT_STREAM(audioStream, MSU1.MSU1_AUDIO_POS, 0); // the same track, moved in a frame run ahead

		partial_frames = 0;
		return;
	}

	if (DataOpen())
	{
        REVERT_STREAM(dataStream, MSU1.MSU1_DATA_POS, 0);
	}

	if (MSU1.MSU1_STATUS & AudioPlaying)
		ReopenAudio();
	else if (PickedTrack())
		ReopenStopped(); // Snes9x PS5 2.13: picked, not playing: open too (as a quick load leaves it; a play command plays it)

	if (msu_resampler)
		msu_resampler->clear();

	partial_frames = 0;
}
