# PixtureFrame hub for Raspberry Pi (prototype)

A small computer you leave plugged in at a house. It does the job of a Mac in hub mode: you send pictures from PixtureFrame on your own Mac, wherever you are, and the hub puts them on that house's Samsung Frame TVs. It only makes outgoing connections, so there's no port to open and no VPN.

It has been tested against a simulated TV and cloud, not yet on a real Pi or a real Frame.

## What you need

- A Raspberry Pi Zero 2 W, or a Raspberry Pi 3, 4 or 5
- A microSD card (8 GB or more) and a way to plug it into your Mac
- A USB power supply and cable. Use a wall charger: a TV's USB port may switch off with the TV.
- A Samsung Frame TV from 2022 or later, on the same network. The Zero 2 W only uses 2.4 GHz Wi-Fi, which is fine as long as it's the same network as the TV and not a guest network.

## Set it up

1. **Write the card.** Open [Raspberry Pi Imager](https://www.raspberrypi.com/software/) on your Mac. Choose your Pi, then **Raspberry Pi OS (other) › Raspberry Pi OS Lite (64-bit)**, then the card. In the customisation steps, set the hostname to `pixturehub`, choose a username and password, enter the Wi-Fi of the house where the hub will live, and turn on SSH. Then write.
2. **Start the Pi.** Put the card in, plug in the power and give it about five minutes the first time.
3. **Install the hub.** With your Mac on the same network, in Terminal:

   ```
   cd ~/Documents/Frame_Uploader/pi-hub
   ./install.sh YOUR-USERNAME@pixturehub.local
   ```

   It asks for the Pi's password twice or more, installs the hub, then starts setup.
4. **Answer the questions.** Sign in with the email of your PixtureFrame account and the code it sends, name the house, and pick the TVs. Each TV asks once about “PixtureFrame Hub”: choose **Allow** with its remote. The TV has to be showing a channel or its home screen, because it can't ask in Art Mode.

The house then appears in **Frame Setup › Remote Frames & Hub…** in PixtureFrame on your Mac.

## The morning screen

The day's calendar and Kay2-dos on the TV, 6:00 to 9:00 AM unless you choose other times, then back to your pictures. It's off until you set it up on the Pi:

```
pixturehub morning
```

It asks for the times, your calendars, your Kay2-Do sign-in and the look, prints what today's screen would say, and can put it up for ten minutes so you can see it. Run it again to change anything or turn it off.

**Calendars** are added by pasting each one's private link. Get it on a computer:

| | Where |
| --- | --- |
| Google | [calendar.google.com](https://calendar.google.com) › Settings › the calendar's name › Integrate calendar › **Secret address in iCal format** |
| Outlook | Outlook on the web › Settings › Calendar › Shared calendars › Publish a calendar › Can view all details › **ICS** link |
| iCloud | [icloud.com/calendar](https://www.icloud.com/calendar) › the button beside the calendar's name › turn on **Public Calendar** › Copy |

- Anyone who has a link can read that calendar until you reset it or stop sharing, so treat it like a password. The hub keeps it in the same private file as its sign-in, and never logs it.
- A work or school account may not offer a link, if its administrator has turned that off.
- The hub looks every ten minutes, but Google, Microsoft and Apple decide how soon a change reaches the link.

**Kay2-Do** has its own sign-in. Copy the link from its email without opening it, because it works once.

- Picking another picture on the TV puts the screen away until tomorrow. It waits while someone's watching TV, and doesn't wake a TV that's asleep.
- Everyone in the room can read it, guests included.
- Emoji are left out, and titles in Chinese, Japanese, Korean and other scripts the font lacks show as boxes.

## Looking after it

On the Pi (`ssh YOUR-USERNAME@pixturehub.local`):

| Command | What it does |
| --- | --- |
| `pixturehub status` | Shows the account, and whether each TV is answering |
| `pixturehub log` | Shows what it's doing, live |
| `pixturehub add-tv` | Adds a TV, or pairs one again |
| `pixturehub remove-tv` | Forgets a TV. Its pictures stay on it |
| `pixturehub morning` | Sets up the morning screen, or turns it off |
| `pixturehub setup` | Goes through setup again, for another account or name |

To update it, run `install.sh` again from a newer copy of this folder. It keeps the sign-in and TVs, and you can press Control-C when setup starts.

## What it does and doesn't do

- Puts pictures you send on the TV and takes off ones you take back. Pictures it didn't put there are never touched.
- Changes the slideshow. With the slideshow off, it shows the newest picture you sent, unless someone is watching the TV or the TV is playing a slideshow of its own.
- Keeps trying a TV that's asleep, and finds it again if its address changes. Turn on **Power On with Mobile** in the TV's network settings so it can be woken.
- **Home only.** Guest and Party need a Mac hub, and so do connected albums, public domain art and Fraimic frames. **Refresh Albums Now** just checks that the pictures you sent are on the TV.
- Pictures sent to a Mac hub stay with that hub. If a Pi takes over from a Mac, send them again.

## Before this could be sold

- **Sign-in:** the hub holds a full sign-in to your account, in a file only its own user can read. Anyone who takes the card can read it, so a lost hub means signing the account out everywhere. A customer's hub needs a key of its own that can only do hub work.
- **Setup:** joining Wi-Fi and signing in from the PixtureFrame app, with no Terminal. The morning screen too: pasting links is fine for one owner, not for customers.
- **Plus:** the morning screen is a Plus feature, and the hub doesn't check for Plus yet.
- **Updates:** signed, and automatic.

## How it works

`hub.py` follows `PixtureFrame/Hub/HubService.swift`, `cloud.py` follows `HubCloud.swift`, and `tv.py` follows `FrameArtClient.swift`, using the same cloud tables. `morning.py`, `card.py` and `kay2do.py` follow the Mac's `Morning/` folder; `calendars.py` has no Mac counterpart, because the Mac reads its own Calendar app. A change to one probably needs the same change in the other. Pictures arrive already sized for the TV, so the Pi never edits them.

Tests: `pip install websocket-client websockets pillow icalendar recurring-ical-events` and the Inter font (`fonts-inter`), then `python3 -m unittest discover tests` in this folder.
