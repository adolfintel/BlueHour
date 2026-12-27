/* nv_display_args.c - parser and editor for NVIDIA demo display arguments.

   Build:
     i686-w64-mingw32-gcc -O2 -Wall -Wextra -std=c11 -o nv_display_args.exe nv_display_args.c

   The program runs under Wine and does not need xrandr or host shell helpers.  It
   understands several args.txt and displayArgs.txt layouts used by the NVIDIA legacy
   demos, and it can list or change the display modes reported by Wine.

   Commands:
     get <file>
     set <file> [--width N] [--height N] [--render-width N] [--render-height N]
                 [--samples N] [--fullscreen true|false]
                 [--format auto|common|displayargs|cascades|candidate|grace|toysetup|creaturesetup|ue4]
     modes [--list] [--test WxH[@FREQ]] [--set WxH[@FREQ]] [--restore]
*/

#include <windows.h>

#include <ctype.h>
#include <errno.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAX_TOKENS 64

enum fmt {
   FMT_UNKNOWN = 0,
   FMT_COMMON,
   FMT_DISPLAYARGS,
   FMT_CASCADES,
   FMT_CANDIDATE,
   FMT_DEMOPARAMS,
   FMT_CS,
   FMT_GRACE,
   FMT_TOYSETUP,
   FMT_CREATURESETUP,
   FMT_SKINNYSETTINGS,
   FMT_UE4
};

struct skinny_edit {
   const char *value;
   size_t offset;
   size_t len;
};

static bool skinny_find_resolution(const char *text, size_t len,
                                   struct skinny_edit *width,
                                   struct skinny_edit *height);
static bool skinny_find_bool(const char *text, size_t len, const char *key,
                             struct skinny_edit *value);
static bool get_skinnysettings(const char *path);
static bool set_skinnysettings(char **text, size_t *len,
                               const char *width, const char *height,
                               const char *samples, const char *fullscreen);

static bool get_ue4_game_user_settings(const char *path);
static bool set_ue4_game_user_settings(char **text, size_t *len,
                                        const char *width, const char *height,
                                        const char *samples, const char *fullscreen);
static bool ue4_key_exists(const char *text, size_t len, const char *key);
static bool ue4_set_default_key(char **text, size_t *len, const char *key,
                                const char *value);

static bool parse_bool(const char *s, bool *out);
static bool parse_int(const char *s, int *out);
static bool grace_find_line(const char *text, size_t *offset, size_t *llen,
                            int *token_count);
static bool get_grace(const char *path);
static bool set_grace(char **text, size_t *len,
                      const char *width, const char *height,
                      const char *samples, const char *fullscreen);

static bool parse_bool(const char *s, bool *out)
{
   if (s == NULL || *s == 0)
      return false;

   if (_stricmp(s, "true") == 0) {
      if (out != NULL)
         *out = true;
      return true;
   }

   if (_stricmp(s, "false") == 0) {
      if (out != NULL)
         *out = false;
      return true;
   }

   return false;
}

static bool toysetup_is_tail(char **tokens, int n, bool *fullscreen,
                             int *width, int *height, int *depth,
                             int *stencil, bool *second_flag)
{
   if (n < 6 || tokens == NULL)
      return false;

   if (!parse_bool(tokens[n - 6], fullscreen))
      return false;

   if (!parse_bool(tokens[n - 5], second_flag))
      return false;

   if (!parse_int(tokens[n - 4], width))
      return false;

   if (!parse_int(tokens[n - 3], height))
      return false;

   if (!parse_int(tokens[n - 2], depth))
      return false;

   if (!parse_int(tokens[n - 1], stencil))
      return false;

   return true;
}

static bool creaturesetup_is_tail(char **tokens, int n, bool *fullscreen,
                                  int *width, int *height, int *depth,
                                  bool *second_flag)
{
   if (n < 5 || tokens == NULL)
      return false;

   if (!parse_bool(tokens[n - 5], fullscreen))
      return false;

   if (!parse_bool(tokens[n - 4], second_flag))
      return false;

   if (!parse_int(tokens[n - 3], width))
      return false;

   if (!parse_int(tokens[n - 2], height))
      return false;

   if (!parse_int(tokens[n - 1], depth))
      return false;

   return true;
}

static bool parse_int(const char *s, int *out)
{
   char *end;
   long v;

   if (s == NULL || *s == 0)
      return false;

   errno = 0;
   v = strtol(s, &end, 10);
   if (errno != 0 || end == s || *end != 0 || v < (-2147483647L - 1) ||
       v > 2147483647L) {
      return false;
   }

   if (out != NULL)
      *out = (int) v;
   return true;
}

static bool is_line_comment(const char *line)
{
   while (*line != 0 && isspace((unsigned char) *line))
      line++;

   return line[0] == '/' && line[1] == '/';
}

static char *dup_range(const char *s, size_t len)
{
   char *d = malloc(len + 1);

   if (d == NULL)
      return NULL;

   memcpy(d, s, len);
   d[len] = 0;
   return d;
}

static char *read_file(const char *path, size_t *out_len)
{
   FILE *f;
   char *buf;
   long len;

   f = fopen(path, "rb");
   if (f == NULL) {
      fprintf(stderr, "cannot open %s: %s\n", path, strerror(errno));
      return NULL;
   }

   if (fseek(f, 0, SEEK_END) != 0) {
      fclose(f);
      return NULL;
   }

   len = ftell(f);
   if (len < 0) {
      fclose(f);
      return NULL;
   }

   rewind(f);
   buf = malloc((size_t) len + 1);
   if (buf == NULL) {
      fclose(f);
      return NULL;
   }

   if (len > 0 && fread(buf, 1, (size_t) len, f) != (size_t) len) {
      free(buf);
      fclose(f);
      return NULL;
   }

   buf[len] = 0;
   fclose(f);

   if (out_len != NULL)
      *out_len = (size_t) len;

   return buf;
}

static int tokenize(char *s, char *tokens[], int max)
{
   int n = 0;
   char *tok = strtok(s, " \t\r\n");

   while (tok != NULL && n < max) {
      tokens[n++] = tok;
      tok = strtok(NULL, " \t\r\n");
   }

   return n;
}

static enum fmt detect_format(const char *text)
{
   const char *p;

   if (strstr(text, "screen_resolution") != NULL &&
       strstr(text, "render_config") != NULL)
      return FMT_SKINNYSETTINGS;

   if (strstr(text, "[/Script/Engine.GameUserSettings]") != NULL)
      return FMT_UE4;

   if (strstr(text, "display resolution") != NULL)
      return FMT_DISPLAYARGS;

   if (strstr(text, "scene pass width/height/samples") != NULL)
      return FMT_CS;

   if (strstr(text, "RenderTarget_Primary") != NULL)
      return FMT_DEMOPARAMS;

   if (strstr(text, "fullscreen mode resolution") != NULL ||
       strstr(text, "if windowed, the client size") != NULL)
      return FMT_CASCADES;

   if (strstr(text, "auto-detect w/max width") != NULL ||
       strstr(text, "number of samples per pixel for FAR render pass") != NULL ||
       strstr(text, "rendering area width") != NULL) {
      return FMT_CANDIDATE;
   }

   {
      size_t grace_offset = 0, grace_len = 0;
      int grace_tokens = 0;
      if (grace_find_line(text, &grace_offset, &grace_len, &grace_tokens))
         return FMT_GRACE;
   }

   {
      const char *q = text;
      bool toy_found = false;

      while (*q != 0) {
         const char *eol = strchr(q, '\n');
         size_t llen = eol == NULL ? strlen(q) : (size_t)(eol - q);
         char *content = dup_range(q, llen);
         char *comment;
         char *tokens[MAX_TOKENS];
         int n;
         bool fs, second;
         int w, h, depth, stencil;

         if (content == NULL)
            return FMT_UNKNOWN;

         comment = strstr(content, "//");
         if (comment != NULL)
            *comment = 0;

         n = tokenize(content, tokens, MAX_TOKENS);
         if (toysetup_is_tail(tokens, n, &fs, &w, &h, &depth, &stencil, &second)) {
            free(content);
            toy_found = true;
            break;
         }

         free(content);
         q = eol == NULL ? q + llen : eol + 1;
      }

      if (toy_found)
         return FMT_TOYSETUP;
   }

   {
      const char *q = text;
      bool creature_found = false;

      while (*q != 0) {
         const char *eol = strchr(q, '\n');
         size_t llen = eol == NULL ? strlen(q) : (size_t)(eol - q);
         char *content = dup_range(q, llen);
         char *comment;
         char *tokens[MAX_TOKENS];
         int n;
         bool fs, second;
         int w, h, depth;

         if (content == NULL)
            return FMT_UNKNOWN;

         comment = strstr(content, "//");
         if (comment != NULL)
            *comment = 0;

         n = tokenize(content, tokens, MAX_TOKENS);
         if (creaturesetup_is_tail(tokens, n, &fs, &w, &h, &depth, &second)) {
            free(content);
            creature_found = true;
            break;
         }

         free(content);
         q = eol == NULL ? q + llen : eol + 1;
      }

      if (creature_found)
         return FMT_CREATURESETUP;
   }

   p = text;
   while (*p != 0) {
      const char *eol = strchr(p, '\n');
      size_t len = eol == NULL ? strlen(p) : (size_t) (eol - p);
      char *line = dup_range(p, len);
      char *content;
      char *comment;
      char *tokens[MAX_TOKENS];
      int n;
      bool is_first_two = false;

      if (line == NULL)
         return FMT_UNKNOWN;

      if (!is_line_comment(line)) {
         content = dup_range(line, len);
         if (content == NULL) {
            free(line);
            return FMT_UNKNOWN;
         }

         comment = strstr(content, "//");
         if (comment != NULL)
            *comment = 0;

         n = tokenize(content, tokens, MAX_TOKENS);
         if (n >= 2 && parse_int(tokens[0], NULL) &&
             parse_int(tokens[1], NULL)) {
            is_first_two = true;
         }

         free(content);
      }

      free(line);
      if (is_first_two)
         return FMT_COMMON;

      p = eol == NULL ? p + len : eol + 1;
   }

   return FMT_UNKNOWN;
}

static const char *fmt_name(enum fmt f)
{
   switch (f) {
   case FMT_DISPLAYARGS: return "displayargs";
   case FMT_CASCADES: return "cascades";
   case FMT_CANDIDATE: return "candidate";
   case FMT_DEMOPARAMS: return "demoparams";
   case FMT_CS: return "cs";
   case FMT_GRACE: return "grace";
   case FMT_TOYSETUP: return "toysetup";
   case FMT_CREATURESETUP: return "creaturesetup";
   case FMT_SKINNYSETTINGS: return "skinnysettings";
   case FMT_UE4: return "ue4";
   case FMT_COMMON: return "common";
   default: return "unknown";
   }
}

static void print_pair(const char *name, const char *value)
{
   printf("%s=%s\n", name, value == NULL ? "" : value);
}

static bool parse_candidate(const char *path)
{
   char *text = NULL;
   size_t len = 0;
   char *p;

   text = read_file(path, &len);
   if (text == NULL)
      return false;

   p = text;
   while (*p != 0) {
      char *eol = strchr(p, '\n');
      size_t llen = eol == NULL ? strlen(p) : (size_t) (eol - p);
      char *line = dup_range(p, llen);
      char *content;
      char *comment;
      char *tokens[MAX_TOKENS];
      int n;
      bool is_candidate = false;
      bool b;

      if (line == NULL) {
         free(text);
         return false;
      }

      if (!is_line_comment(line)) {
         content = dup_range(line, llen);
         if (content == NULL) {
            free(line);
            free(text);
            return false;
         }

         comment = strstr(content, "//");
         if (comment != NULL)
            *comment = 0;

         n = tokenize(content, tokens, MAX_TOKENS);

         if ((n == 5 || n == 6) && parse_int(tokens[0], NULL) &&
             parse_int(tokens[1], NULL)) {
            const char *fs_token = n == 5 ? tokens[4] : tokens[5];
            is_candidate = parse_bool(fs_token, &b);
         }

         if (is_candidate) {
            int w, h, rw, rh;
            float stretch;
            bool fs;

            parse_int(tokens[0], &w);
            parse_int(tokens[1], &h);
            parse_int(tokens[2], &rw);
            parse_int(tokens[3], &rh);
            stretch = 1.0f;
            fs = false;

            if (n == 5) {
               parse_bool(tokens[4], &fs);
            } else {
               stretch = (float) strtod(tokens[4], NULL);
               parse_bool(tokens[5], &fs);
            }

            char buf[64];
            snprintf(buf, sizeof(buf), "%d", w);
            print_pair("width", buf);
            snprintf(buf, sizeof(buf), "%d", h);
            print_pair("height", buf);
            snprintf(buf, sizeof(buf), "%d", rw);
            print_pair("render_width", buf);
            snprintf(buf, sizeof(buf), "%d", rh);
            print_pair("render_height", buf);
            snprintf(buf, sizeof(buf), "%g", (double) stretch);
            print_pair("stretch", buf);
            print_pair("fullscreen", fs ? "true" : "false");

            free(content);
            free(line);
            free(text);
            return true;
         }

         free(content);
      }

      free(line);
      p = eol == NULL ? p + llen : eol + 1;
   }

   free(text);
   return false;
}

static bool get_common(const char *path)
{
   char *text = read_file(path, NULL);
   char *p;
   int stage = 0;
   bool found = false;

   if (text == NULL)
      return false;

   p = text;
   while (*p != 0) {
      char *eol = strchr(p, '\n');
      size_t llen = eol == NULL ? strlen(p) : (size_t) (eol - p);
      char *line = dup_range(p, llen);
      char *content;
      char *comment;
      char *tokens[MAX_TOKENS];
      int n;
      bool b;
      int iv;
      char buf[64];

      if (line == NULL) {
         free(text);
         return false;
      }

      if (!is_line_comment(line)) {
         content = dup_range(line, llen);
         if (content == NULL) {
            free(line);
            free(text);
            return false;
         }

         comment = strstr(content, "//");
         if (comment != NULL)
            *comment = 0;

         n = tokenize(content, tokens, MAX_TOKENS);

         if (stage == 0 && n == 1 && parse_bool(tokens[0], &b)) {
            /* Squid places the fullscreen flag before the display size. Other
             * common files place it after the samples line, so this is kept
             * as an optional pre-size line and does not advance the state.
             */
            print_pair("fullscreen", b ? "true" : "false");
            found = true;
         } else if (stage == 0 && n >= 2 && parse_int(tokens[0], NULL) &&
                    parse_int(tokens[1], NULL)) {
            print_pair("width", tokens[0]);
            print_pair("height", tokens[1]);
            found = true;
            stage = 1;
         } else if (stage == 1 && n >= 3 && parse_int(tokens[0], &iv)) {
            print_pair("color_bits", tokens[0]);
            print_pair("depth_bits", tokens[1]);
            print_pair("stencil_bits", tokens[2]);
            stage = 2;
         } else if (stage == 2 && n == 1 && parse_int(tokens[0], NULL)) {
            print_pair("samples", tokens[0]);
            stage = 3;
         } else if (stage == 3 && n >= 1 && parse_bool(tokens[0], &b)) {
            print_pair("fullscreen", b ? "true" : "false");
            found = true;
            stage = 4;
         }

         free(content);
      }

      free(line);
      p = eol == NULL ? p + llen : eol + 1;
      (void) buf;
   }

   free(text);
   return found;
}

static bool get_displayargs(const char *path)
{
   char *text = read_file(path, NULL);
   char *p;
   int stage = 0;
   bool found = false;

   if (text == NULL)
      return false;

   p = text;
   while (*p != 0) {
      char *eol = strchr(p, '\n');
      size_t llen = eol == NULL ? strlen(p) : (size_t) (eol - p);
      char *line = dup_range(p, llen);
      char *content;
      char *comment;
      char *tokens[MAX_TOKENS];
      int n;
      bool b;

      if (line == NULL) {
         free(text);
         return false;
      }

      if (!is_line_comment(line)) {
         content = dup_range(line, llen);
         if (content == NULL) {
            free(line);
            free(text);
            return false;
         }

         comment = strstr(content, "//");
         if (comment != NULL)
            *comment = 0;

         n = tokenize(content, tokens, MAX_TOKENS);

         if (stage == 0 && n >= 2) {
            print_pair("display_width", tokens[0]);
            print_pair("display_height", tokens[1]);
            found = true;
            stage = 1;
         } else if (stage == 1 && n >= 2) {
            print_pair("render_width", tokens[0]);
            print_pair("render_height", tokens[1]);
            stage = 2;
         } else if (stage == 2 && n >= 1) {
            print_pair("aspect_ratio", tokens[0]);
            stage = 3;
         } else if (stage == 3 && n >= 1) {
            print_pair("samples", tokens[0]);
            stage = 4;
         } else if (stage == 4 && n >= 3) {
            print_pair("color_bits", tokens[0]);
            print_pair("depth_bits", tokens[1]);
            print_pair("stencil_bits", tokens[2]);
            stage = 5;
         } else if (stage == 5 && n >= 1 && parse_bool(tokens[0], &b)) {
            print_pair("fullscreen", b ? "true" : "false");
            found = true;
            stage = 6;
         }

         free(content);
      }

      free(line);
      p = eol == NULL ? p + llen : eol + 1;
   }

   free(text);
   return found;
}

static bool get_demoparams(const char *path)
{
   char *text = read_file(path, NULL);
   char *p;
   bool found = false;

   if (text == NULL)
      return false;

   p = text;
   while (*p != 0) {
      char *eol = strchr(p, '\n');
      size_t llen = eol == NULL ? strlen(p) : (size_t) (eol - p);
      char *line = dup_range(p, llen);
      char *content;
      char *comment;
      char *tokens[MAX_TOKENS];
      int n;

      if (line == NULL) {
         free(text);
         return false;
      }

      if (!is_line_comment(line)) {
         content = dup_range(line, llen);
         if (content == NULL) {
            free(line);
            free(text);
            return false;
         }

         comment = strstr(content, "//");
         if (comment != NULL)
            *comment = 0;

         n = tokenize(content, tokens, MAX_TOKENS);

         if (n >= 4 && strcmp(tokens[1], "=") == 0 &&
             parse_int(tokens[2], NULL) && parse_int(tokens[3], NULL)) {
            printf("%s_width=%s\n", tokens[0], tokens[2]);
            printf("%s_height=%s\n", tokens[0], tokens[3]);
            found = true;
         } else if (n >= 3 && strcmp(tokens[1], "=") == 0) {
            print_pair(tokens[0], tokens[2]);
            found = true;
         }

         free(content);
      }

      free(line);
      p = eol == NULL ? p + llen : eol + 1;
   }

   free(text);
   return found;
}

static bool get_cs(const char *path)
{
   char *text = read_file(path, NULL);
   char *p;
   bool found = false;
   int stage = 0;

   if (text == NULL)
      return false;

   p = text;
   while (*p != 0 && stage < 5) {
      char *eol = strchr(p, '\n');
      size_t llen = eol == NULL ? strlen(p) : (size_t) (eol - p);
      char *line = dup_range(p, llen);
      char *content;
      char *comment;
      char *tokens[MAX_TOKENS];
      int n;

      if (line == NULL) {
         free(text);
         return false;
      }

      if (!is_line_comment(line)) {
         content = dup_range(line, llen);
         if (content == NULL) {
            free(line);
            free(text);
            return false;
         }

         comment = strstr(content, "//");
         if (comment != NULL)
            *comment = 0;

         n = tokenize(content, tokens, MAX_TOKENS);

         if (n >= 3 && parse_int(tokens[0], NULL) && parse_int(tokens[1], NULL) &&
             parse_int(tokens[2], NULL)) {
            if (stage == 0) {
               print_pair("width", tokens[0]);
               print_pair("height", tokens[1]);
               print_pair("samples", tokens[2]);
               stage = 1;
               found = true;
            } else if (stage == 3) {
               print_pair("scene_width", tokens[0]);
               print_pair("scene_height", tokens[1]);
               print_pair("scene_samples", tokens[2]);
               stage = 4;
               found = true;
            } else if (stage == 4) {
               print_pair("refl_width", tokens[0]);
               print_pair("refl_height", tokens[1]);
               print_pair("refl_samples", tokens[2]);
               stage = 5;
               found = true;
            }
         } else if (stage == 1 && n >= 1) {
            print_pair("fullscreen", tokens[0]);
            stage = 2;
            found = true;
         } else if (stage == 2 && n >= 1) {
            print_pair("hdr", tokens[0]);
            stage = 3;
            found = true;
         }

         free(content);
      }

      free(line);
      p = eol == NULL ? p + llen : eol + 1;
   }

   free(text);
   return found;
}

static bool get_toysetup(const char *path)
{
   char *text = read_file(path, NULL);
   char *p;

   if (text == NULL)
      return false;

   p = text;
   while (*p != 0) {
      char *eol = strchr(p, '\n');
      size_t llen = eol == NULL ? strlen(p) : (size_t)(eol - p);
      char *content = dup_range(p, llen);
      char *comment;
      char *tokens[MAX_TOKENS];
      int n;
      bool fs, second;
      int w, h, depth, stencil;
      char buf[64];

      if (content == NULL) {
         free(text);
         return false;
      }

      comment = strstr(content, "//");
      if (comment != NULL)
         *comment = 0;

      n = tokenize(content, tokens, MAX_TOKENS);
      if (toysetup_is_tail(tokens, n, &fs, &w, &h, &depth, &stencil, &second)) {
         snprintf(buf, sizeof(buf), "%d", w); print_pair("width", buf);
         snprintf(buf, sizeof(buf), "%d", h); print_pair("height", buf);
         snprintf(buf, sizeof(buf), "%d", depth); print_pair("depth", buf);
         snprintf(buf, sizeof(buf), "%d", stencil); print_pair("stencil", buf);
         print_pair("fullscreen", fs ? "true" : "false");
         print_pair("second_flag", second ? "true" : "false");

         free(content);
         free(text);
         return true;
      }

      free(content);
      p = eol == NULL ? p + llen : eol + 1;
   }

   free(text);
   return false;
}

static bool get_creaturesetup(const char *path)
{
   char *text = read_file(path, NULL);
   char *p;

   if (text == NULL)
      return false;

   p = text;
   while (*p != 0) {
      char *eol = strchr(p, '\n');
      size_t llen = eol == NULL ? strlen(p) : (size_t)(eol - p);
      char *content = dup_range(p, llen);
      char *comment;
      char *tokens[MAX_TOKENS];
      int n;
      bool fs, second;
      int w, h, depth;
      char buf[64];

      if (content == NULL) {
         free(text);
         return false;
      }

      comment = strstr(content, "//");
      if (comment != NULL)
         *comment = 0;

      n = tokenize(content, tokens, MAX_TOKENS);
      if (creaturesetup_is_tail(tokens, n, &fs, &w, &h, &depth, &second)) {
         snprintf(buf, sizeof(buf), "%d", w); print_pair("width", buf);
         snprintf(buf, sizeof(buf), "%d", h); print_pair("height", buf);
         snprintf(buf, sizeof(buf), "%d", depth); print_pair("depth", buf);
         print_pair("fullscreen", fs ? "true" : "false");
         print_pair("second_flag", second ? "true" : "false");

         free(content);
         free(text);
         return true;
      }

      free(content);
      p = eol == NULL ? p + llen : eol + 1;
   }

   free(text);
   return false;
}

static int get_cmd(const char *path, enum fmt forced)
{
   enum fmt fmt = forced;

   if (fmt == FMT_UNKNOWN) {
      char *text = read_file(path, NULL);

      if (text == NULL)
         return 1;

      fmt = detect_format(text);
      free(text);
   }

   printf("path=%s\n", path);
   printf("format=%s\n", fmt_name(fmt));

   switch (fmt) {
   case FMT_DISPLAYARGS:
      return get_displayargs(path) ? 0 : 1;
   case FMT_DEMOPARAMS:
      return get_demoparams(path) ? 0 : 1;
   case FMT_CS:
      return get_cs(path) ? 0 : 1;
   case FMT_GRACE:
      return get_grace(path) ? 0 : 1;
   case FMT_TOYSETUP:
      return get_toysetup(path) ? 0 : 1;
   case FMT_CREATURESETUP:
      return get_creaturesetup(path) ? 0 : 1;
   case FMT_SKINNYSETTINGS:
      return get_skinnysettings(path) ? 0 : 1;
   case FMT_UE4:
      return get_ue4_game_user_settings(path) ? 0 : 1;
   case FMT_CANDIDATE:
      return parse_candidate(path) ? 0 : 1;
   case FMT_COMMON:
   case FMT_CASCADES:
      return get_common(path) ? 0 : 1;
   default:
      return 1;
   }
}

static bool line_at(char *text, size_t len, size_t offset,
                    char **line, size_t *line_len, size_t *next_offset)
{
   char *eol;
   size_t llen;
   size_t nlen;

   if (offset >= len)
      return false;

   eol = strchr(text + offset, '\n');
   llen = eol == NULL ? len - offset : (size_t) (eol - (text + offset));

   *line = dup_range(text + offset, llen);
   if (*line == NULL)
      return false;

   nlen = eol == NULL ? 0 : 1;
   *line_len = llen;
   *next_offset = offset + llen + nlen;
   return true;
}

static bool replace_at(char **text, size_t *len, size_t offset, size_t old_len,
                       const char *new_line)
{
   char *buf;
   size_t head = offset;
   size_t new_len = strlen(new_line);
   size_t tail;

   if (*text == NULL || offset > *len || old_len > *len - offset)
      return false;

   tail = *len - (offset + old_len);

   buf = malloc(head + new_len + tail + 1);
   if (buf == NULL)
      return false;

   memcpy(buf, *text, head);
   memcpy(buf + head, new_line, new_len);
   memcpy(buf + head + new_len, *text + offset + old_len, tail);
   buf[head + new_len + tail] = 0;

   free(*text);
   *text = buf;
   *len = head + new_len + tail;
   return true;
}

static bool set_line_tokens(const char *line, const char *const *vals,
                            int val_count, char **out)
{
   const char *comment = strstr(line, "//");
   size_t content_len = comment == NULL ? strlen(line) : (size_t) (comment - line);
   const char *p = line;
   const char *leading_end;
   size_t leading;
   size_t token_end[MAX_TOKENS];
   int tok_count = 0;
   size_t total;
   char *o;
   size_t written;
   int i;

   if (line == NULL || vals == NULL || val_count <= 0)
      return false;

   while (p < line + content_len && isspace((unsigned char) *p))
      p++;

   leading_end = p;
   leading = (size_t) (leading_end - line);

   while (p < line + content_len && tok_count < MAX_TOKENS) {
      const char *start;

      while (p < line + content_len && isspace((unsigned char) *p))
         p++;

      start = p;
      while (p < line + content_len && !isspace((unsigned char) *p))
         p++;

      if (p == start)
         break;

      token_end[tok_count] = (size_t) (p - line);
      tok_count++;
   }

   if (tok_count < val_count)
      return false;

   total = leading + 1;
   for (i = 0; i < val_count; i++)
      total += strlen(vals[i]) + 1;
   total += strlen(line + token_end[val_count - 1]) + 1;

   o = malloc(total);
   if (o == NULL)
      return false;

   memcpy(o, line, leading);
   written = leading;
   o[written] = 0;

   for (i = 0; i < val_count; i++) {
      size_t l = strlen(vals[i]);
      memcpy(o + written, vals[i], l);
      written += l;
      o[written++] = ' ';
   }

   while (written > leading && o[written - 1] == ' ')
      written--;

   strcpy(o + written, line + token_end[val_count - 1]);

   if (comment != NULL && o[written] == 0)
      strcpy(o + written, comment);

   *out = o;
   return true;
}

static bool edit_line_at(char **text, size_t *len, size_t offset, size_t llen,
                         const char *line, const char *const *vals, int nvals,
                         size_t *new_len)
{
   char *replacement;

   if (!set_line_tokens(line, vals, nvals, &replacement))
      return false;

   if (!replace_at(text, len, offset, llen, replacement)) {
      free(replacement);
      return false;
   }

   if (new_len != NULL)
      *new_len = strlen(replacement);

   free(replacement);
   return true;
}

static bool grace_point_scale_string(int width, int height, char *out, size_t out_len)
{
   float scale;
   float scale_512_x, scale_512_y;
   float scale_256_x, scale_256_y;

   if (out == NULL || out_len == 0 || width <= 0 || height <= 0)
      return false;

   /* Grace writes bubble point sizes as if the main viewport were the demo's
    * own 1024x768 mode.  For larger viewports we keep the same physical size
    * along the smaller axis, then split the main scale back into the square
    * 512 and 256 reflection targets using the real aspect ratio. */
   scale = (float) width / 1024.0f;
   if ((float) height / 768.0f < scale)
      scale = (float) height / 768.0f;

   scale_512_x = scale * (512.0f / (float) width);
   scale_512_y = scale * (512.0f / (float) height);
   scale_256_x = scale * (256.0f / (float) width);
   scale_256_y = scale * (256.0f / (float) height);

   snprintf(out, out_len,
            "%dx%d:%.6f:%.6f,"
            "512x512:%.6f:%.6f,256x256:%.6f:%.6f",
            width, height, scale, scale,
            scale_512_x, scale_512_y,
            scale_256_x, scale_256_y);
   return true;
}

static int grace_parse_line_tokens(char *line, char *tokens[], int max,
                                   bool *fullscreen, int *width, int *height,
                                   int *samples)
{
   char *comment;
   int n;
   int w = 0, h = 0, s = 0;
   bool fs = false;

   if (line == NULL || tokens == NULL || max < 4)
      return 0;

   comment = strstr(line, "//");
   if (comment != NULL)
      *comment = 0;

   n = tokenize(line, tokens, max);
   if (n < 4)
      return 0;

   if (!parse_bool(tokens[0], &fs) || !parse_int(tokens[1], &w) ||
       !parse_int(tokens[2], &h) || !parse_int(tokens[3], &s) ||
       w <= 0 || h <= 0 || s < 0) {
      return 0;
   }

   if (fullscreen != NULL)
      *fullscreen = fs;
   if (width != NULL)
      *width = w;
   if (height != NULL)
      *height = h;
   if (samples != NULL)
      *samples = s;

   return n;
}

static bool grace_find_line(const char *text, size_t *offset, size_t *llen,
                            int *token_count)
{
   size_t pos = 0;

   if (text == NULL || offset == NULL || llen == NULL ||
       token_count == NULL)
      return false;

   while (*text != 0) {
      const char *eol = strchr(text, '\n');
      size_t len = eol == NULL ? strlen(text) : (size_t) (eol - text);
      char *line;
      char *tokens[MAX_TOKENS];
      bool fs;
      int w, h, s;
      int n;

      if (len == 0) {
         if (eol == NULL)
            break;
         text = eol + 1;
         pos += len + 1;
         continue;
      }

      line = dup_range(text, len);
      if (line == NULL)
         return false;

      n = grace_parse_line_tokens(line, tokens, MAX_TOKENS, &fs, &w, &h, &s);
      if (n >= 4) {
         free(line);
         *offset = pos;
         *llen = len;
         *token_count = n;
         return true;
      }

      free(line);

      if (eol == NULL)
         break;
      text = eol + 1;
      pos += len + 1;
   }

   return false;
}

static bool get_grace(const char *path)
{
   char *text = read_file(path, NULL);
   size_t offset = 0, llen = 0;
   char *line;
   char *tokens[MAX_TOKENS];
   int token_count = 0;
   bool fullscreen;
   int width = 0, height = 0, samples = 0;
   char scale[160];

   if (text == NULL)
      return false;

   if (!grace_find_line(text, &offset, &llen, &token_count)) {
      free(text);
      return false;
   }

   line = dup_range(text + offset, llen);
   if (line == NULL) {
      free(text);
      return false;
   }

   if (grace_parse_line_tokens(line, tokens, MAX_TOKENS, &fullscreen, &width,
                               &height, &samples) < 4) {
      free(line);
      free(text);
      return false;
   }

   print_pair("fullscreen", fullscreen ? "true" : "false");
   {
      char buf[32];
      snprintf(buf, sizeof(buf), "%d", width);
      print_pair("width", buf);
      snprintf(buf, sizeof(buf), "%d", height);
      print_pair("height", buf);
      snprintf(buf, sizeof(buf), "%d", samples);
      print_pair("samples", buf);
   }

   if (grace_point_scale_string(width, height, scale, sizeof(scale)))
      print_pair("point_scale", scale);

   free(line);
   free(text);
   return true;
}

static bool set_grace(char **text, size_t *len,
                      const char *width, const char *height,
                      const char *samples, const char *fullscreen)
{
   size_t offset = 0, llen = 0;
   char *old_line;
   char *tokens[MAX_TOKENS];
   int token_count = 0;
   bool current_fullscreen;
   int current_width = 0, current_height = 0, current_samples = 0;
   char new_width[32], new_height[32], new_samples[32];
   char replacement[512];
   int out_width, out_height;
   const char *out_samples;
   const char *out_fullscreen;
   char scale[160];

   if (!grace_find_line(*text, &offset, &llen, &token_count))
      return false;

   old_line = dup_range(*text + offset, llen);
   if (old_line == NULL)
      return false;

   if (grace_parse_line_tokens(old_line, tokens, MAX_TOKENS, &current_fullscreen,
                               &current_width, &current_height,
                               &current_samples) < 4) {
      free(old_line);
      return false;
   }

   out_width = width != NULL ? atoi(width) : current_width;
   out_height = height != NULL ? atoi(height) : current_height;
   if (out_width <= 0 || out_height <= 0) {
      free(old_line);
      return false;
   }

   if (fullscreen != NULL) {
      bool b;
      if (!parse_bool(fullscreen, &b)) {
         free(old_line);
         return false;
      }
      out_fullscreen = b ? "true" : "false";
   } else {
      out_fullscreen = current_fullscreen ? "true" : "false";
   }

   if (samples != NULL) {
      int s;
      if (!parse_int(samples, &s) || s < 0) {
         free(old_line);
         return false;
      }
      snprintf(new_samples, sizeof(new_samples), "%d", s);
      out_samples = new_samples;
   } else {
      snprintf(new_samples, sizeof(new_samples), "%d", current_samples);
      out_samples = new_samples;
   }

   snprintf(new_width, sizeof(new_width), "%d", out_width);
   snprintf(new_height, sizeof(new_height), "%d", out_height);

   snprintf(replacement, sizeof(replacement), "%s %s %s %s %s",
            out_fullscreen, new_width, new_height, out_samples,
            token_count >= 5 ? tokens[4] : "false");

   if (!replace_at(text, len, offset, llen, replacement)) {
      free(old_line);
      return false;
   }

   print_pair("fullscreen", out_fullscreen);
   print_pair("width", new_width);
   print_pair("height", new_height);
   print_pair("samples", out_samples);

   if (grace_point_scale_string(out_width, out_height, scale, sizeof(scale)))
      print_pair("point_scale", scale);

   free(old_line);
   return true;
}

static bool set_common(char **text, size_t *len,
                       const char *width, const char *height,
                       const char *samples, const char *fullscreen)
{
   size_t offset = 0;
   int stage = 0;
   bool found_any = false;

   while (offset < *len) {
      char *line;
      size_t llen;
      size_t next;
      char *content;
      char *comment;
      char *tokens[MAX_TOKENS];
      int n;
      bool b;
      int iv;

      if (!line_at(*text, *len, offset, &line, &llen, &next))
         return false;

      if (!is_line_comment(line)) {
         content = dup_range(line, llen);
         if (content == NULL) {
            free(line);
            return false;
         }

         comment = strstr(content, "//");
         if (comment != NULL)
            *comment = 0;

         n = tokenize(content, tokens, MAX_TOKENS);

         if (stage == 0 && n == 1 && parse_bool(tokens[0], &b)) {
            /* See get_common(): Squid has the fullscreen flag before the
             * display size. This branch must not advance the state, because
             * the usual width/height line still follows it.
             */
            if (fullscreen != NULL) {
               const char *vals[1] = { fullscreen };
               if (edit_line_at(text, len, offset, llen, line, vals, 1, &llen))
                  next = offset + llen;
            }
            found_any = true;
         } else if (stage == 0 && n >= 2 && parse_int(tokens[0], NULL) &&
                    parse_int(tokens[1], NULL)) {
            if (width != NULL && height != NULL) {
               const char *vals[2] = { width, height };
               if (edit_line_at(text, len, offset, llen, line, vals, 2, &llen))
                  next = offset + llen;
            }
            stage = 1;
            found_any = true;
         } else if (stage == 1 && n >= 3 && parse_int(tokens[0], &iv)) {
            stage = 2;
         } else if (stage == 2 && n == 1 && parse_int(tokens[0], NULL)) {
            if (samples != NULL) {
               const char *vals[1] = { samples };
               if (edit_line_at(text, len, offset, llen, line, vals, 1, &llen))
                  next = offset + llen;
            }
            stage = 3;
         } else if (stage == 3 && n >= 1 && parse_bool(tokens[0], &b)) {
            if (fullscreen != NULL) {
               const char *vals[1] = { fullscreen };
               if (edit_line_at(text, len, offset, llen, line, vals, 1, &llen))
                  next = offset + llen;
            }
            stage = 4;
         }

         free(content);
      }

      offset = next;
      free(line);
   }

   return found_any;
}

static bool set_displayargs(char **text, size_t *len,
                            const char *width, const char *height,
                            const char *rw, const char *rh,
                            const char *samples, const char *fullscreen)
{
   size_t offset = 0;
   int stage = 0;
   bool found_any = false;

   while (offset < *len) {
      char *line;
      size_t llen;
      size_t next;
      char *content;
      char *comment;
      char *tokens[MAX_TOKENS];
      int n;
      bool b;

      if (!line_at(*text, *len, offset, &line, &llen, &next))
         return false;

      if (!is_line_comment(line)) {
         content = dup_range(line, llen);
         if (content == NULL) {
            free(line);
            return false;
         }

         comment = strstr(content, "//");
         if (comment != NULL)
            *comment = 0;

         n = tokenize(content, tokens, MAX_TOKENS);

         if (stage == 0 && n >= 2) {
            if (width != NULL && height != NULL) {
               const char *vals[2] = { width, height };
               if (edit_line_at(text, len, offset, llen, line, vals, 2, &llen))
                  next = offset + llen;
            }
            stage = 1;
            found_any = true;
         } else if (stage == 1 && n >= 2) {
            if (rw != NULL && rh != NULL) {
               const char *vals[2] = { rw, rh };
               if (edit_line_at(text, len, offset, llen, line, vals, 2, &llen))
                  next = offset + llen;
            }
            stage = 2;
         } else if (stage == 2 && n >= 1) {
            stage = 3;
         } else if (stage == 3 && n >= 1 && parse_int(tokens[0], NULL)) {
            if (samples != NULL) {
               const char *vals[1] = { samples };
               if (edit_line_at(text, len, offset, llen, line, vals, 1, &llen))
                  next = offset + llen;
            }
            stage = 4;
         } else if (stage == 4 && n >= 3 && parse_int(tokens[0], NULL)) {
            stage = 5;
         } else if (stage == 5 && n >= 1 && parse_bool(tokens[0], &b)) {
            if (fullscreen != NULL) {
               const char *vals[1] = { fullscreen };
               if (edit_line_at(text, len, offset, llen, line, vals, 1, &llen))
                  next = offset + llen;
            }
            stage = 6;
         }

         free(content);
      }

      offset = next;
      free(line);
   }

   return found_any;
}

static bool set_demoparams(char **text, size_t *len, const char *rw, const char *rh)
{
   size_t offset = 0;
   bool changed = false;

   if (rw == NULL || rh == NULL)
      return false;

   while (offset < *len) {
      char *line;
      size_t llen;
      size_t next;
      char *content;
      char *comment;
      char *tokens[MAX_TOKENS];
      int n;

      if (!line_at(*text, *len, offset, &line, &llen, &next))
         return false;

      if (!is_line_comment(line)) {
         content = dup_range(line, llen);
         if (content == NULL) {
            free(line);
            return false;
         }

         comment = strstr(content, "//");
         if (comment != NULL)
            *comment = 0;

         n = tokenize(content, tokens, MAX_TOKENS);

         if (n >= 4 && strcmp(tokens[1], "=") == 0 &&
             strcmp(tokens[0], "RenderTarget_Primary") == 0 &&
             parse_int(tokens[2], NULL) && parse_int(tokens[3], NULL)) {
            const char *vals[4] = { tokens[0], "=", rw, rh };

            if (edit_line_at(text, len, offset, llen, line, vals, 4, NULL)) {
               changed = true;
               free(content);
               free(line);
               break;
            }
         }

         free(content);
      }

      offset = next;
      free(line);
   }

   return changed;
}

static bool set_candidate(char **text, size_t *len,
                          const char *width, const char *height,
                          const char *rw, const char *rh,
                          const char *fullscreen)
{
   size_t offset = 0;
   bool changed = false;

   while (offset < *len) {
      char *line;
      size_t llen;
      size_t next;
      char *content;
      char *comment;
      char *tokens[MAX_TOKENS];
      int n;
      bool b;

      if (!line_at(*text, *len, offset, &line, &llen, &next))
         return false;

      if (!is_line_comment(line)) {
         content = dup_range(line, llen);
         if (content == NULL) {
            free(line);
            return false;
         }

         comment = strstr(content, "//");
         if (comment != NULL)
            *comment = 0;

         n = tokenize(content, tokens, MAX_TOKENS);

         if ((n == 5 || n == 6) && parse_int(tokens[0], NULL) &&
             parse_int(tokens[1], NULL)) {
            const char *fs_token = n == 5 ? tokens[4] : tokens[5];

            if (parse_bool(fs_token, &b)) {
               const char *vals[MAX_TOKENS];
               int i;

               for (i = 0; i < n; i++)
                  vals[i] = tokens[i];

               if (width != NULL)
                  vals[0] = width;
               if (height != NULL)
                  vals[1] = height;
               if (rw != NULL)
                  vals[2] = rw;
               if (rh != NULL)
                  vals[3] = rh;
               if (fullscreen != NULL)
                  vals[n - 1] = fullscreen;

               if (edit_line_at(text, len, offset, llen, line, vals, n, NULL)) {
                  changed = true;
                  free(content);
                  free(line);
                  break;
               }
            }
         }

         free(content);
      }

      offset = next;
      free(line);
   }

   return changed;
}

static bool write_file(const char *path, const char *text, size_t len, bool no_backup)
{
   char backup[512];
   FILE *f;

   if (strcmp(path, "-") == 0) {
      fwrite(text, 1, len, stdout);
      return true;
   }

   SetFileAttributesA(path, FILE_ATTRIBUTE_NORMAL);
   if (!no_backup) {
      snprintf(backup, sizeof(backup), "%s.nvargsorig", path);
      if (GetFileAttributesA(backup) == INVALID_FILE_ATTRIBUTES) {
         /* A UE4 config created by this tool can legitimately have no previous
          * file: there is nothing to back up. */
         if (GetFileAttributesA(path) != INVALID_FILE_ATTRIBUTES &&
             !CopyFileA(path, backup, TRUE)) {
            fprintf(stderr, "cannot create backup %s: %lu\n", backup,
                    (unsigned long) GetLastError());
            return false;
         }
      }
   }

   f = fopen(path, "wb");
   if (f == NULL) {
      fprintf(stderr, "cannot write %s: %s\n", path, strerror(errno));
      return false;
   }

   fwrite(text, 1, len, f);
   fclose(f);
   return true;
}

static bool set_cs(char **text, size_t *len,
                   const char *width, const char *height,
                   const char *samples, const char *fullscreen,
                   const char *scene_w, const char *scene_h, const char *scene_samples,
                   const char *refl_w, const char *refl_h, const char *refl_samples)
{
   size_t offset = 0;
   int stage = 0;
   bool found_any = false;

   while (offset < *len) {
      char *line;
      size_t llen;
      size_t next;
      char *content;
      char *comment;
      char *tokens[MAX_TOKENS];
      int n;
      bool b;

      if (!line_at(*text, *len, offset, &line, &llen, &next))
         return false;

      if (!is_line_comment(line)) {
         content = dup_range(line, llen);
         if (content == NULL) {
            free(line);
            return false;
         }

         comment = strstr(content, "//");
         if (comment != NULL)
            *comment = 0;

         n = tokenize(content, tokens, MAX_TOKENS);

         if (n >= 3 && parse_int(tokens[0], NULL) && parse_int(tokens[1], NULL) &&
             parse_int(tokens[2], NULL)) {
            if (stage == 0) {
               const char *vals[3] = {
                  width == NULL ? tokens[0] : width,
                  height == NULL ? tokens[1] : height,
                  samples == NULL ? tokens[2] : samples
               };

               if (edit_line_at(text, len, offset, llen, line, vals, 3, NULL)) {
                  found_any = true;
                  stage = 1;
               }
            } else if (stage == 3) {
               const char *vals[3] = {
                  scene_w == NULL ? tokens[0] : scene_w,
                  scene_h == NULL ? tokens[1] : scene_h,
                  scene_samples == NULL ? tokens[2] : scene_samples
               };

               if (edit_line_at(text, len, offset, llen, line, vals, 3, NULL)) {
                  found_any = true;
                  stage = 4;
               }
            } else if (stage == 4) {
               const char *vals[3] = {
                  refl_w == NULL ? tokens[0] : refl_w,
                  refl_h == NULL ? tokens[1] : refl_h,
                  refl_samples == NULL ? tokens[2] : refl_samples
               };

               if (edit_line_at(text, len, offset, llen, line, vals, 3, NULL)) {
                  found_any = true;
                  stage = 5;
               }
            }
         } else if (stage == 1 && n >= 1 && parse_bool(tokens[0], &b)) {
            const char *vals[1] = { fullscreen == NULL ? tokens[0] : fullscreen };

            if (edit_line_at(text, len, offset, llen, line, vals, 1, NULL)) {
               found_any = true;
               stage = 2;
            }
         } else if (stage == 2 && n >= 1 && parse_bool(tokens[0], &b)) {
            stage = 3;
         }

         free(content);
      }

      offset = next;
      free(line);

      if (stage >= 5)
         break;
   }

   return found_any;
}

static bool set_toysetup(char **text, size_t *len,
                         const char *width, const char *height,
                         const char *fullscreen)
{
   size_t offset = 0;
   bool found_any = false;

   while (offset < *len) {
      char *line;
      size_t llen;
      size_t next;
      char *content;
      char *comment;
      char *tokens[MAX_TOKENS];
      int n;
      bool fs, second;
      int w, h, depth, stencil;

      if (!line_at(*text, *len, offset, &line, &llen, &next))
         return false;

      if (!is_line_comment(line)) {
         content = dup_range(line, llen);
         if (content == NULL) {
            free(line);
            return false;
         }

         comment = strstr(content, "//");
         if (comment != NULL)
            *comment = 0;

         n = tokenize(content, tokens, MAX_TOKENS);
         if (toysetup_is_tail(tokens, n, &fs, &w, &h, &depth, &stencil, &second)) {
            const char *src_comment = strstr(line, "//");
            size_t out_len;
            char *out;
            int i;
            bool edited = false;

            out_len = strlen(line) + 64;
            if (width != NULL) out_len += strlen(width);
            if (height != NULL) out_len += strlen(height);
            if (fullscreen != NULL) out_len += strlen(fullscreen);
            out = malloc(out_len);
            if (out == NULL) {
               free(content);
               free(line);
               return false;
            }

            out[0] = 0;
            for (i = 0; i < n; i++) {
               const char *tok = tokens[i];

               if (i == n - 6 && fullscreen != NULL) {
                  tok = fullscreen;
                  edited = true;
               } else if (i == n - 4 && width != NULL) {
                  tok = width;
                  edited = true;
               } else if (i == n - 3 && height != NULL) {
                  tok = height;
                  edited = true;
               }

               if (i > 0)
                  strcat(out, " ");
               strcat(out, tok);
            }

            if (src_comment != NULL && out[0] != 0) {
               strcat(out, " ");
               strcat(out, src_comment);
            }

            if (edited) {
               if (!replace_at(text, len, offset, llen, out)) {
                  free(out);
                  free(content);
                  free(line);
                  return false;
               }
               free(out);
               next = offset + strlen(*text + offset);
               /* The replacement is on one line. Skip to its next newline. */
               {
                  char *nl = strchr(*text + offset, '\n');
                  next = nl == NULL ? *len : (size_t)(nl - *text) + 1;
               }
               found_any = true;
            }
         }

         free(content);
      }

      offset = next;
      free(line);
   }

   return found_any;
}

static bool set_creaturesetup(char **text, size_t *len,
                              const char *width, const char *height,
                              const char *fullscreen)
{
   size_t offset = 0;
   bool found_any = false;

   while (offset < *len) {
      char *line;
      size_t llen;
      size_t next;
      char *content;
      char *comment;
      char *tokens[MAX_TOKENS];
      int n;
      bool fs, second;
      int w, h, depth;

      if (!line_at(*text, *len, offset, &line, &llen, &next))
         return false;

      if (!is_line_comment(line)) {
         content = dup_range(line, llen);
         if (content == NULL) {
            free(line);
            return false;
         }

         comment = strstr(content, "//");
         if (comment != NULL)
            *comment = 0;

         n = tokenize(content, tokens, MAX_TOKENS);
         if (creaturesetup_is_tail(tokens, n, &fs, &w, &h, &depth, &second)) {
            const char *src_comment = strstr(line, "//");
            size_t out_len;
            char *out;
            int i;
            bool edited = false;

            out_len = strlen(line) + 64;
            if (width != NULL) out_len += strlen(width);
            if (height != NULL) out_len += strlen(height);
            if (fullscreen != NULL) out_len += strlen(fullscreen);
            out = malloc(out_len);
            if (out == NULL) {
               free(content);
               free(line);
               return false;
            }

            out[0] = 0;
            for (i = 0; i < n; i++) {
               const char *tok = tokens[i];

               if (i == n - 5 && fullscreen != NULL) {
                  tok = fullscreen;
                  edited = true;
               } else if (i == n - 3 && width != NULL) {
                  tok = width;
                  edited = true;
               } else if (i == n - 2 && height != NULL) {
                  tok = height;
                  edited = true;
               }

               if (i > 0)
                  strcat(out, " ");
               strcat(out, tok);
            }

            if (src_comment != NULL && out[0] != 0) {
               strcat(out, " ");
               strcat(out, src_comment);
            }

            if (edited) {
               if (!replace_at(text, len, offset, llen, out)) {
                  free(out);
                  free(content);
                  free(line);
                  return false;
               }
               free(out);
               next = offset + strlen(*text + offset);
               /* The replacement is on one line. Skip to its next newline. */
               {
                  char *nl = strchr(*text + offset, '\n');
                  next = nl == NULL ? *len : (size_t)(nl - *text) + 1;
               }
               found_any = true;
            }
         }

         free(content);
      }

      offset = next;
      free(line);
   }

   return found_any;
}

static size_t skinny_skip_ws_comments(const char *text, size_t len, size_t pos)
{
   while (pos < len) {
      if (isspace((unsigned char) text[pos])) {
         pos++;
      } else if (pos + 1 < len && text[pos] == '/' && text[pos + 1] == '/') {
         pos += 2;
         while (pos < len && text[pos] != '\n')
            pos++;
      } else {
         break;
      }
   }

   return pos;
}

static bool skinny_read_token(const char *text, size_t len, size_t *pos,
                              char *value, size_t *tok_len,
                              size_t *offset)
{
   size_t start;
   size_t n;

   if (text == NULL || pos == NULL || value == NULL || tok_len == NULL ||
       offset == NULL || len == 0)
      return false;

   *pos = skinny_skip_ws_comments(text, len, *pos);
   if (*pos >= len)
      return false;

   if (text[*pos] == '=' || text[*pos] == '[' || text[*pos] == ']' ||
       text[*pos] == ',' || text[*pos] == '{' || text[*pos] == '}') {
      value[0] = text[*pos];
      value[1] = 0;
      *tok_len = 1;
      *offset = *pos;
      (*pos)++;
      return true;
   }

   if (text[*pos] == '"') {
      start = *pos;
      (*pos)++;
      while (*pos < len && text[*pos] != '"')
         (*pos)++;
      if (*pos < len)
         (*pos)++;

      n = *pos - start;
      if (n == 0)
         return false;

      if (n >= 64)
         n = 63;

      memcpy(value, text + start, n);
      value[n] = 0;
      *tok_len = n;
      *offset = start;
      return true;
   }

   start = *pos;
   while (*pos < len && !isspace((unsigned char) text[*pos]) &&
          text[*pos] != '=' && text[*pos] != '[' && text[*pos] != ']' &&
          text[*pos] != ',' && text[*pos] != '{' && text[*pos] != '}' &&
          !(text[*pos] == '/' && *pos + 1 < len && text[*pos + 1] == '/'))
      (*pos)++;

   n = *pos - start;
   if (n == 0)
      return false;

   if (n >= 64)
      n = 63;

   memcpy(value, text + start, n);
   value[n] = 0;
   *tok_len = n;
   *offset = start;
   return true;
}

static bool skinny_find_resolution(const char *text, size_t len,
                                   struct skinny_edit *width,
                                   struct skinny_edit *height)
{
   size_t pos = 0;
   char token[64], next[64];
   size_t tok_len, next_len;
   size_t offset, next_offset;
   size_t width_offset = 0, height_offset = 0;
   size_t width_len = 0, height_len = 0;

   if (text == NULL || width == NULL || height == NULL)
      return false;

   while (skinny_read_token(text, len, &pos, token, &tok_len, &offset)) {
      if (strcmp(token, "screen_resolution") != 0)
         continue;

      if (!skinny_read_token(text, len, &pos, next, &next_len, &next_offset) ||
          strcmp(next, "=") != 0)
         continue;

      if (!skinny_read_token(text, len, &pos, next, &next_len, &next_offset) ||
          strcmp(next, "[") != 0)
         continue;

      if (!skinny_read_token(text, len, &pos, next, &next_len, &next_offset) ||
          !parse_int(next, NULL))
         continue;

      width_offset = next_offset;
      width_len = next_len;

      if (!skinny_read_token(text, len, &pos, next, &next_len, &next_offset) ||
          strcmp(next, "]") != 0) {
         if (strcmp(next, ",") == 0) {
            if (!skinny_read_token(text, len, &pos, next, &next_len, &next_offset) ||
                !parse_int(next, NULL))
               continue;
         } else if (!parse_int(next, NULL)) {
            continue;
         }
      }

      height_offset = next_offset;
      height_len = next_len;

      if (!skinny_read_token(text, len, &pos, next, &next_len, &next_offset) ||
          strcmp(next, "]") != 0)
         continue;

      width->offset = width_offset;
      width->len = width_len;
      height->offset = height_offset;
      height->len = height_len;
      return true;
   }

   return false;
}

static bool skinny_find_bool(const char *text, size_t len, const char *key,
                             struct skinny_edit *value)
{
   size_t pos = 0;
   char token[64], next[64];
   size_t tok_len, next_len;
   size_t offset, next_offset;
   bool b;

   if (text == NULL || key == NULL || value == NULL)
      return false;

   while (skinny_read_token(text, len, &pos, token, &tok_len, &offset)) {
      if (strcmp(token, key) != 0)
         continue;

      if (!skinny_read_token(text, len, &pos, next, &next_len, &next_offset) ||
          strcmp(next, "=") != 0)
         continue;

      if (!skinny_read_token(text, len, &pos, next, &next_len, &next_offset) ||
          !parse_bool(next, &b))
         continue;

      value->offset = next_offset;
      value->len = next_len;
      return true;
   }

   return false;
}

static bool skinny_find_line_start(const char *text, size_t len, const char *key,
                                   size_t *line_start)
{
   size_t pos = 0;
   char token[64];
   size_t tok_len;
   size_t offset;

   if (text == NULL || key == NULL || line_start == NULL)
      return false;

   while (skinny_read_token(text, len, &pos, token, &tok_len, &offset)) {
      if (strcmp(token, key) != 0)
         continue;

      while (offset > 0 && text[offset - 1] != '\n')
         offset--;

      *line_start = offset;
      return true;
   }

   return false;
}

static bool get_skinnysettings(const char *path)
{
   size_t len = 0;
   char *text = read_file(path, &len);
   struct skinny_edit w, h, fs;

   if (text == NULL)
      return false;

   if (!skinny_find_resolution(text, len, &w, &h)) {
      free(text);
      return false;
   }

   {
      char *s;

      s = dup_range(text + w.offset, w.len);
      print_pair("width", s);
      free(s);

      s = dup_range(text + h.offset, h.len);
      print_pair("height", s);
      free(s);
   }

   if (skinny_find_bool(text, len, "fullscreen", &fs)) {
      char *s = dup_range(text + fs.offset, fs.len);
      print_pair("fullscreen", s);
      free(s);
   }

   free(text);
   return true;
}

static bool set_skinnysettings(char **text, size_t *len,
                               const char *width, const char *height,
                               const char *samples, const char *fullscreen)
{
   struct skinny_edit edits[3];
   struct skinny_edit w, h, fs;
   struct skinny_edit tmp;
   int n = 0;
   int i, j;
   bool insert_fullscreen = false;

   if (text == NULL || len == NULL)
      return false;

   if (width != NULL && height != NULL) {
      if (!skinny_find_resolution(*text, *len, &w, &h))
         return false;

      w.value = width;
      h.value = height;
      edits[n++] = w;
      edits[n++] = h;
   }

   if (fullscreen != NULL) {
      if (skinny_find_bool(*text, *len, "fullscreen", &fs)) {
         fs.value = fullscreen;
         edits[n++] = fs;
      } else {
         insert_fullscreen = true;
      }
   }

   if (n == 0 && !insert_fullscreen)
      return false;

   (void) samples;

   for (i = 0; i < n; i++) {
      for (j = i + 1; j < n; j++) {
         if (edits[j].offset > edits[i].offset) {
            tmp = edits[i];
            edits[i] = edits[j];
            edits[j] = tmp;
         }
      }
   }

   for (i = 0; i < n; i++) {
      if (!replace_at(text, len, edits[i].offset, edits[i].len, edits[i].value))
         return false;
   }

   if (insert_fullscreen) {
      char ins[128];
      int ins_len;
      size_t insert_at = *len;

      ins_len = snprintf(ins, sizeof(ins), "fullscreen = %s\n", fullscreen);
      if (ins_len <= 0 || (size_t) ins_len >= sizeof(ins))
         return false;

      if (!skinny_find_line_start(*text, *len, "screen_resolution", &insert_at))
         insert_at = *len;

      if (!replace_at(text, len, insert_at, 0, ins))
         return false;
   }

   return true;
}

static bool set_file(const char *path, enum fmt fmt,
                     const char *width, const char *height,
                     const char *rw, const char *rh,
                     const char *samples, const char *fullscreen,
                     const char *scene_w, const char *scene_h, const char *scene_samples,
                     const char *refl_w, const char *refl_h, const char *refl_samples,
                     bool no_backup)
{
   size_t len = 0;
   char *text;
   bool ok;

   text = read_file(path, &len);
   if (text == NULL) {
      if (fmt != FMT_UE4)
         return false;

      len = 0;
      text = calloc(1, 1);
      if (text == NULL)
         return false;
   }

   switch (fmt) {
   case FMT_DISPLAYARGS:
      ok = set_displayargs(&text, &len, width, height, rw, rh, samples,
                           fullscreen);
      break;
   case FMT_CANDIDATE:
      ok = set_candidate(&text, &len, width, height, rw, rh, fullscreen);
      break;
   case FMT_DEMOPARAMS:
      ok = set_demoparams(&text, &len, rw, rh);
      break;
   case FMT_CS:
      ok = set_cs(&text, &len, width, height, samples, fullscreen,
                  scene_w, scene_h, scene_samples, refl_w, refl_h, refl_samples);
      break;
   case FMT_GRACE:
      ok = set_grace(&text, &len, width, height, samples, fullscreen);
      break;
   case FMT_TOYSETUP:
      ok = set_toysetup(&text, &len, width, height, fullscreen);
      break;
   case FMT_CREATURESETUP:
      ok = set_creaturesetup(&text, &len, width, height, fullscreen);
      break;
   case FMT_SKINNYSETTINGS:
      ok = set_skinnysettings(&text, &len, width, height, samples, fullscreen);
      break;
   case FMT_UE4:
      ok = set_ue4_game_user_settings(&text, &len, width, height, samples, fullscreen);
      break;
   case FMT_CASCADES:
   case FMT_COMMON:
   default:
      ok = set_common(&text, &len, width, height, samples, fullscreen);
      break;
   }

   if (ok)
      ok = write_file(path, text, len, no_backup);

   free(text);
   return ok;
}

static bool restore_file(const char *path)
{
   char backup[512];

   snprintf(backup, sizeof(backup), "%s.nvargsorig", path);
   if (GetFileAttributesA(backup) == INVALID_FILE_ATTRIBUTES)
      return true;

   SetFileAttributesA(backup, FILE_ATTRIBUTE_NORMAL);
   SetFileAttributesA(path, FILE_ATTRIBUTE_NORMAL);
   if (!CopyFileA(backup, path, FALSE)) {
      fprintf(stderr, "cannot restore %s from %s: %lu\n", path, backup,
              (unsigned long) GetLastError());
      return false;
   }

   printf("restored=%s\n", path);
   return true;
}

static enum fmt parse_format_name(const char *s)
{
   if (_stricmp(s, "auto") == 0)
      return FMT_UNKNOWN;
   if (_stricmp(s, "common") == 0)
      return FMT_COMMON;
   if (_stricmp(s, "displayargs") == 0)
      return FMT_DISPLAYARGS;
   if (_stricmp(s, "cascades") == 0)
      return FMT_CASCADES;
   if (_stricmp(s, "candidate") == 0)
      return FMT_CANDIDATE;
   if (_stricmp(s, "demoparams") == 0)
      return FMT_DEMOPARAMS;
   if (_stricmp(s, "cs") == 0)
      return FMT_CS;
   if (_stricmp(s, "grace") == 0)
      return FMT_GRACE;
   if (_stricmp(s, "toysetup") == 0)
      return FMT_TOYSETUP;
   if (_stricmp(s, "creaturesetup") == 0)
      return FMT_CREATURESETUP;
   if (_stricmp(s, "skinnysettings") == 0)
      return FMT_SKINNYSETTINGS;
   if (_stricmp(s, "ue4") == 0 || _stricmp(s, "gameusersettings") == 0)
      return FMT_UE4;
   return FMT_UNKNOWN;
}

static bool ue4_line_key(const char *line, size_t llen, const char *key)
{
   size_t start = 0;
   size_t klen = strlen(key);

   while (start < llen && isspace((unsigned char) line[start]))
      start++;

   if (start + klen >= llen)
      return false;
   if (_strnicmp(line + start, key, klen) != 0)
      return false;
   if (line[start + klen] != '=')
      return false;

   return true;
}

static bool ue4_get_value(const char *text, size_t len, const char *key,
                          char *out, size_t out_len)
{
   size_t offset = 0;
   size_t klen = strlen(key);

   while (offset < len) {
      const char *nl = memchr(text + offset, '\n', len - offset);
      size_t llen = nl == NULL ? len - offset : (size_t) (nl - (text + offset));

      if (ue4_line_key(text + offset, llen, key)) {
         size_t start = 0;
         size_t end = llen;

         while (start < end && isspace((unsigned char) text[offset + start]))
            start++;
         while (start + klen < end && text[offset + start + klen] != '=')
            start++;
         start += klen + 1;

         while (end > start && isspace((unsigned char) text[offset + end - 1]))
            end--;

         {
            size_t vlen = end > start ? end - start : 0;
            if (vlen >= out_len)
               vlen = out_len - 1;
            memcpy(out, text + offset + start, vlen);
            out[vlen] = 0;
         }
         return true;
      }

      if (nl == NULL)
         break;
      offset += llen + 1;
   }

   return false;
}

static bool get_ue4_game_user_settings(const char *path)
{
   char *text;
   size_t len = 0;
   char val[64];

   text = read_file(path, &len);
   if (text == NULL)
      return false;

   if (ue4_get_value(text, len, "ResolutionSizeX", val, sizeof(val)))
      print_pair("width", val);
   if (ue4_get_value(text, len, "ResolutionSizeY", val, sizeof(val)))
      print_pair("height", val);
   if (ue4_get_value(text, len, "LastUserConfirmedResolutionSizeX", val, sizeof(val)))
      print_pair("confirmed_width", val);
   if (ue4_get_value(text, len, "LastUserConfirmedResolutionSizeY", val, sizeof(val)))
      print_pair("confirmed_height", val);
   if (ue4_get_value(text, len, "FullscreenMode", val, sizeof(val)))
      print_pair("fullscreen_mode", val);

   free(text);
   return true;
}

static bool ue4_key_exists(const char *text, size_t len, const char *key)
{
   size_t offset = 0;

   while (offset < len) {
      const char *nl = memchr(text + offset, '\n', len - offset);
      size_t llen = nl == NULL ? len - offset : (size_t) (nl - (text + offset));

      if (ue4_line_key(text + offset, llen, key))
         return true;

      if (nl == NULL)
         break;
      offset += llen + 1;
   }

   return false;
}

static bool ue4_set_key(char **text, size_t *len, const char *key, const char *value)
{
   bool found = false;
   size_t offset = 0;

   if (strstr(*text, "[/Script/Engine.GameUserSettings]") == NULL) {
      if (!replace_at(text, len, 0, 0, "[/Script/Engine.GameUserSettings]\r\n"))
         return false;
   }

   while (offset < *len) {
      char *nl = memchr(*text + offset, '\n', *len - offset);
      size_t llen = nl == NULL ? *len - offset : (size_t) (nl - (*text + offset));

      if (ue4_line_key(*text + offset, llen, key)) {
         bool crlf = nl != NULL && llen > 0 && (*text + offset)[llen - 1] == '\r';

         if (!found) {
            size_t new_len = strlen(key) + 1 + strlen(value) + (crlf ? 1 : 0);
            char *replacement = malloc(new_len + 1);

            if (replacement == NULL)
               return false;

            memcpy(replacement, key, strlen(key));
            replacement[strlen(key)] = '=';
            memcpy(replacement + strlen(key) + 1, value, strlen(value));
            if (crlf)
               replacement[new_len - 1] = '\r';
            replacement[new_len] = 0;

            if (!replace_at(text, len, offset, llen, replacement)) {
               free(replacement);
               return false;
            }
            free(replacement);
            found = true;
            offset += new_len + (nl == NULL ? 0 : 1);
            continue;
         }

         /* A duplicate key is not expected in UE4 ini; remove later ones. */
         if (!replace_at(text, len, offset, llen + (nl == NULL ? 0 : 1), ""))
            return false;
         continue;
      }

      offset += llen + (nl == NULL ? 0 : 1);
   }

   if (!found) {
      size_t sep_len = 0;
      size_t tail_len = 0;
      const char *sep = NULL;
      const char *tail = NULL;
      char *replacement;
      size_t new_len;
      bool crlf = false;

      if (*len >= 2 && (*text)[*len - 2] == '\r' && (*text)[*len - 1] == '\n')
         crlf = true;
      else if (*len > 0 && (*text)[*len - 1] == '\n')
         crlf = false;
      else if (*len >= 1 && (*text)[*len - 1] == '\r')
         crlf = true;
      else
         crlf = true;

      tail = crlf ? "\r\n" : "\n";
      tail_len = strlen(tail);

      if (*len == 0 || (*len > 0 && (*text)[*len - 1] == '\n'))
         sep = "";
      else if (*len > 0 && (*text)[*len - 1] == '\r')
         sep = crlf ? "\n" : "\r\n";
      else
         sep = crlf ? "\r\n" : "\n";

      sep_len = strlen(sep);
      new_len = sep_len + strlen(key) + 1 + strlen(value) + tail_len;
      replacement = malloc(new_len + 1);
      if (replacement == NULL)
         return false;

      memcpy(replacement, sep, sep_len);
      memcpy(replacement + sep_len, key, strlen(key));
      replacement[sep_len + strlen(key)] = '=';
      memcpy(replacement + sep_len + strlen(key) + 1, value, strlen(value));
      memcpy(replacement + sep_len + strlen(key) + 1 + strlen(value), tail, tail_len);
      replacement[new_len] = 0;

      if (!replace_at(text, len, *len, 0, replacement)) {
         free(replacement);
         return false;
      }
      free(replacement);
   }

   return true;
}

static bool ue4_set_default_key(char **text, size_t *len, const char *key,
                                const char *value)
{
   if (ue4_key_exists(*text, *len, key))
      return true;

   return ue4_set_key(text, len, key, value);
}

static bool set_ue4_game_user_settings(char **text, size_t *len,
                                       const char *width, const char *height,
                                       const char *samples, const char *fullscreen)
{
   const char *fs_value = NULL;

   if (width != NULL && *width != 0) {
      if (!ue4_set_key(text, len, "ResolutionSizeX", width))
         return false;
   }

   if (height != NULL && *height != 0) {
      if (!ue4_set_key(text, len, "ResolutionSizeY", height))
         return false;
   }

   if (width != NULL && *width != 0) {
      if (!ue4_set_key(text, len, "LastUserConfirmedResolutionSizeX", width))
         return false;
   }

   if (height != NULL && *height != 0) {
      if (!ue4_set_key(text, len, "LastUserConfirmedResolutionSizeY", height))
         return false;
   }

   if (fullscreen != NULL && *fullscreen != 0) {
      bool fs;

      if (!parse_bool(fullscreen, &fs))
         return false;

      /* UE4 FullscreenMode values: 0=fullscreen, 1=windowed, 2=fullscreen-windowed. */
      fs_value = fs ? "0" : "1";

      if (!ue4_set_key(text, len, "FullscreenMode", fs_value))
         return false;
      if (!ue4_set_key(text, len, "LastConfirmedFullscreenMode", fs_value))
         return false;

      if (width != NULL && height != NULL && *width != 0 && *height != 0) {
         if (!ue4_set_key(text, len, "bUseDesktopResolutionForFullscreen", "False"))
            return false;
      }
   }

   /* Keep the file complete enough for UE4's own loader on first creation.
    * Existing user choices are not overwritten. Version=5 is what UE4 uses to
    * know that this config has already been migrated. */
   if (!ue4_set_default_key(text, len, "bUseVSync", "False"))
      return false;
   if (!ue4_set_default_key(text, len, "WindowPosX", "-1"))
      return false;
   if (!ue4_set_default_key(text, len, "WindowPosY", "-1"))
      return false;
   if (!ue4_set_default_key(text, len, "Version", "5"))
      return false;

   /* UE4 GameUserSettings has no sample-count key: `--samples` is accepted for
    * command-line symmetry but intentionally does not synthesize a quality
    * setting here. */
   (void) samples;

   return true;
}

static int set_cmd(const char *path, enum fmt forced,
                   const char *width, const char *height,
                   const char *rw, const char *rh,
                   const char *samples, const char *fullscreen,
                   const char *scene_w, const char *scene_h, const char *scene_samples,
                   const char *refl_w, const char *refl_h, const char *refl_samples,
                   bool no_backup)
{
   enum fmt fmt = forced;

   if (fmt == FMT_UNKNOWN) {
      size_t len = 0;
      char *text = read_file(path, &len);

      if (text == NULL)
         return 1;

      fmt = detect_format(text);
      free(text);
   }

   return set_file(path, fmt, width, height, rw, rh, samples, fullscreen,
                   scene_w, scene_h, scene_samples, refl_w, refl_h, refl_samples,
                   no_backup) ? 0 : 1;
}

static bool primary_device_name(char *name, size_t name_len)
{
   DISPLAY_DEVICEA dd;

   memset(&dd, 0, sizeof(dd));
   dd.cb = sizeof(dd);

   if (!EnumDisplayDevicesA(NULL, 0, &dd, 0))
      return false;

   if (dd.DeviceName[0] == 0)
      return false;

   strncpy(name, dd.DeviceName, name_len - 1);
   name[name_len - 1] = 0;
   return true;
}

static int detect_cmd(void)
{
   DEVMODEA dm;
   char device[32];
   int attempt;
   int w, h;

   for (attempt = 0; attempt < 5; attempt++) {
      memset(&dm, 0, sizeof(dm));
      dm.dmSize = sizeof(dm);
      if (EnumDisplaySettingsExA(NULL, ENUM_CURRENT_SETTINGS, &dm, 0) &&
          dm.dmPelsWidth > 0 && dm.dmPelsHeight > 0) {
         printf("%lu %lu\n", (unsigned long) dm.dmPelsWidth, (unsigned long) dm.dmPelsHeight);
         return 0;
      }

      memset(&dm, 0, sizeof(dm));
      dm.dmSize = sizeof(dm);
      if (primary_device_name(device, sizeof(device)) &&
          EnumDisplaySettingsExA(device, ENUM_CURRENT_SETTINGS, &dm, 0) &&
          dm.dmPelsWidth > 0 && dm.dmPelsHeight > 0) {
         printf("%lu %lu\n", (unsigned long) dm.dmPelsWidth, (unsigned long) dm.dmPelsHeight);
         return 0;
      }

      Sleep(200);
   }

   w = GetSystemMetrics(SM_CXSCREEN);
   h = GetSystemMetrics(SM_CYSCREEN);
   if (w > 0 && h > 0) {
      printf("%d %d\n", w, h);
      return 0;
   }

   return 1;
}

static void list_modes(void)
{
   DEVMODEA dm;
   char device[32];
   int i = 0;

   if (!primary_device_name(device, sizeof(device))) {
      printf("current:\nnone\n");
      return;
   }

   printf("device=%s\n", device);

   memset(&dm, 0, sizeof(dm));
   dm.dmSize = sizeof(dm);

   printf("current:\n");
   if (EnumDisplaySettingsExA(device, ENUM_CURRENT_SETTINGS, &dm, 0)) {
      printf("W=%d H=%d bpp=%d freq=%d\n",
             (int) dm.dmPelsWidth, (int) dm.dmPelsHeight,
             (int) dm.dmBitsPerPel, (int) dm.dmDisplayFrequency);
   } else {
      printf("none\n");
   }

   printf("modes:\n");
   memset(&dm, 0, sizeof(dm));
   dm.dmSize = sizeof(dm);

   while (EnumDisplaySettingsExA(device, i, &dm, 0)) {
      printf("index=%d W=%d H=%d bpp=%d freq=%d\n",
             i, (int) dm.dmPelsWidth, (int) dm.dmPelsHeight,
             (int) dm.dmBitsPerPel, (int) dm.dmDisplayFrequency);
      memset(&dm, 0, sizeof(dm));
      dm.dmSize = sizeof(dm);
      i++;
   }
}

static bool parse_resolution(const char *s, int *w, int *h, int *freq)
{
   char *end;
   int a, b, f = 0;

   a = (int) strtol(s, &end, 10);
   if (*end != 'x' && *end != 'X')
      return false;

   s = end + 1;
   b = (int) strtol(s, &end, 10);

   if (*end == '@') {
      s = end + 1;
      f = (int) strtol(s, &end, 10);
   }

   *w = a;
   *h = b;
   *freq = f;
   return a > 0 && b > 0;
}

static int modes_cmd(bool list, const char *test_res, const char *set_res,
                     bool restore)
{
   DEVMODEA dm;

   if (restore) {
      char device[32];
      int r;

      if (!primary_device_name(device, sizeof(device))) {
         fprintf(stderr, "no primary display device\n");
         return 1;
      }

      r = ChangeDisplaySettingsExA(device, NULL, NULL, 0, NULL);
      printf("restore=%d\n", r);
      return r == DISP_CHANGE_SUCCESSFUL ? 0 : 1;
   }

   if (list || (test_res == NULL && set_res == NULL))
      list_modes();

   if (test_res != NULL) {
      int w, h, f;
      int r;

      if (!parse_resolution(test_res, &w, &h, &f)) {
         fprintf(stderr, "bad resolution\n");
         return 2;
      }

      char device[32];

      if (!primary_device_name(device, sizeof(device))) {
         fprintf(stderr, "no primary display device\n");
         return 1;
      }

      memset(&dm, 0, sizeof(dm));
      dm.dmSize = sizeof(dm);
      dm.dmPelsWidth = (DWORD) w;
      dm.dmPelsHeight = (DWORD) h;
      dm.dmBitsPerPel = 32;
      dm.dmDisplayFrequency = (DWORD) (f == 0 ? 60 : f);
      dm.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_BITSPERPEL |
                    DM_DISPLAYFREQUENCY;

      r = ChangeDisplaySettingsExA(device, &dm, NULL, CDS_TEST, NULL);
      printf("test=%d\n", r);
      return r == DISP_CHANGE_SUCCESSFUL ? 0 : 1;
   }

   if (set_res != NULL) {
      int w, h, f;
      int r;

      if (!parse_resolution(set_res, &w, &h, &f)) {
         fprintf(stderr, "bad resolution\n");
         return 2;
      }

      char device[32];

      if (!primary_device_name(device, sizeof(device))) {
         fprintf(stderr, "no primary display device\n");
         return 1;
      }

      memset(&dm, 0, sizeof(dm));
      dm.dmSize = sizeof(dm);
      dm.dmPelsWidth = (DWORD) w;
      dm.dmPelsHeight = (DWORD) h;
      dm.dmBitsPerPel = 32;
      dm.dmDisplayFrequency = (DWORD) (f == 0 ? 60 : f);
      dm.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_BITSPERPEL |
                    DM_DISPLAYFREQUENCY;

      r = ChangeDisplaySettingsExA(device, &dm, NULL, CDS_FULLSCREEN, NULL);
      printf("set=%d\n", r);
      return r == DISP_CHANGE_SUCCESSFUL ? 0 : 1;
   }

   return 0;
}

static void usage(void)
{
   fprintf(stderr,
      "nv_display_args - NVIDIA legacy demo args parser and display mode helper\n"
      "commands:\n"
      "  get <file>\n"
      "  detect\n"
      "  restore <file>\n"
      "  set <file> [--width N] [--height N] [--render-width N]\n"
      "             [--render-height N] [--render-target-primary WxH]\n"
      "             [--samples N] [--scene-target WxH[@SAMPLES]]\n"
      "             [--reflection-target WxH[@SAMPLES]]\n"
      "             [--fullscreen true|false] [--no-backup]\n"
      "             [--format auto|common|displayargs|cascades|candidate|demoparams|cs|grace|toysetup|creaturesetup|skinnysettings]\n"
      "  modes [--list] [--test WxH[@FREQ]] [--set WxH[@FREQ]] [--restore]\n");
}

int main(int argc, char **argv)
{
   enum fmt fmt = FMT_UNKNOWN;
   const char *cmd = argc > 1 ? argv[1] : NULL;
   const char *path = NULL;
   const char *width = NULL, *height = NULL;
   const char *rw = NULL, *rh = NULL;
   char rw_buf[32], rh_buf[32];
   const char *scw = NULL, *sch = NULL, *scs = NULL;
   const char *rlw = NULL, *rlh = NULL, *rls = NULL;
   char scw_buf[32], sch_buf[32], scs_buf[32];
   char rlw_buf[32], rlh_buf[32], rls_buf[32];
   const char *samples = NULL, *fullscreen = NULL;
   const char *test_res = NULL, *set_res = NULL;
   bool list = false, restore = false, no_backup = false;
   int i;

   if (cmd == NULL) {
      usage();
      return 2;
   }

   for (i = 2; i < argc; i++) {
      const char *a = argv[i];

      if (path == NULL && a[0] != '-')
         path = a;

      if (_stricmp(a, "--width") == 0 && i + 1 < argc)
         width = argv[++i];
      else if (_stricmp(a, "--height") == 0 && i + 1 < argc)
         height = argv[++i];
      else if (_stricmp(a, "--render-width") == 0 && i + 1 < argc)
         rw = argv[++i];
      else if (_stricmp(a, "--render-height") == 0 && i + 1 < argc)
         rh = argv[++i];
      else if (_stricmp(a, "--render-target-primary") == 0 && i + 1 < argc) {
         int rw_num = 0, rh_num = 0, freq = 0;
         i++;

         if (!parse_resolution(argv[i], &rw_num, &rh_num, &freq)) {
            fprintf(stderr, "bad render target size\n");
            return 2;
         }

         snprintf(rw_buf, sizeof(rw_buf), "%d", rw_num);
         snprintf(rh_buf, sizeof(rh_buf), "%d", rh_num);
         rw = rw_buf;
         rh = rh_buf;
      }
      else if (_stricmp(a, "--scene-target") == 0 && i + 1 < argc) {
         int w = 0, h = 0, s = 0;
         i++;

         if (!parse_resolution(argv[i], &w, &h, &s)) {
            fprintf(stderr, "bad scene target\n");
            return 2;
         }

         snprintf(scw_buf, sizeof(scw_buf), "%d", w);
         snprintf(sch_buf, sizeof(sch_buf), "%d", h);
         scw = scw_buf;
         sch = sch_buf;

         if (s > 0) {
            snprintf(scs_buf, sizeof(scs_buf), "%d", s);
            scs = scs_buf;
         }
      }
      else if (_stricmp(a, "--reflection-target") == 0 && i + 1 < argc) {
         int w = 0, h = 0, s = 0;
         i++;

         if (!parse_resolution(argv[i], &w, &h, &s)) {
            fprintf(stderr, "bad reflection target\n");
            return 2;
         }

         snprintf(rlw_buf, sizeof(rlw_buf), "%d", w);
         snprintf(rlh_buf, sizeof(rlh_buf), "%d", h);
         rlw = rlw_buf;
         rlh = rlh_buf;

         if (s > 0) {
            snprintf(rls_buf, sizeof(rls_buf), "%d", s);
            rls = rls_buf;
         }
      }
      else if (_stricmp(a, "--samples") == 0 && i + 1 < argc)
         samples = argv[++i];
      else if (_stricmp(a, "--fullscreen") == 0 && i + 1 < argc)
         fullscreen = argv[++i];
      else if (_stricmp(a, "--no-backup") == 0)
         no_backup = true;
      else if (_stricmp(a, "--format") == 0 && i + 1 < argc)
         fmt = parse_format_name(argv[++i]);
      else if (_stricmp(a, "--list") == 0)
         list = true;
      else if (_stricmp(a, "--restore") == 0)
         restore = true;
      else if (_stricmp(a, "--test") == 0 && i + 1 < argc)
         test_res = argv[++i];
      else if (_stricmp(a, "--set") == 0 && i + 1 < argc)
         set_res = argv[++i];
   }

   if (_stricmp(cmd, "restore") == 0) {
      if (path == NULL) {
         usage();
         return 2;
      }
      return restore_file(path) ? 0 : 1;
   }

   if (_stricmp(cmd, "detect") == 0)
      return detect_cmd();

   if (_stricmp(cmd, "get") == 0) {
      if (path == NULL) {
         usage();
         return 2;
      }
      return get_cmd(path, fmt);
   }

   if (_stricmp(cmd, "set") == 0) {
      if (path == NULL) {
         usage();
         return 2;
      }
      return set_cmd(path, fmt, width, height, rw, rh, samples, fullscreen,
                     scw, sch, scs, rlw, rlh, rls, no_backup);
   }

   if (_stricmp(cmd, "modes") == 0)
      return modes_cmd(list, test_res, set_res, restore);

   usage();
   return 2;
}
