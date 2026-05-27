import express from 'express'
import cors from 'cors'
import dotenv from 'dotenv'
import OpenAI from 'openai'


dotenv.config()

const app = express()

app.use(cors())
app.use(express.json({ limit: '30mb' }))

const openai = new OpenAI({
  apiKey: process.env.OPENAI_API_KEY,
})

app.post('/api/tryon', async (req, res) => {
  try {
    const { photoBase64, outfitDescription } = req.body

    if (!photoBase64 || !outfitDescription) {
      return res.status(400).json({
        error: { message: 'Missing photoBase64 or outfitDescription' }
      })
    }

    const result = await openai.responses.create({
      model: "gpt-4.1-mini",

      input: [
        {
          role: "user",
          content: [
            {
              type: "input_text",
              text: `

Keep the SAME exact person, SAME face, SAME hairstyle, SAME body proportions.

Only change the clothing.

New outfit:
${outfitDescription}

Photorealistic fashion photography.
Natural lighting.
High detail.
Realistic fabric textures.
             `
            },
            {
              type: "input_image",
  image_url: `data:image/jpeg;base64,${photoBase64.replace(/^data:image\/\w+;base64,/, '')}`
            }
          ]
        }
      ],

      tools: [
        {
          type: "image_generation"
        }
      ]
    })

    const imageData = result.output
      .filter(item => item.type === "image_generation_call")[0]
      .result


   res.json({
  imageBase64: imageData,
  imageMime: 'image/png',
    })

  } catch (err) {
    console.error(err)

    res.status(500).json({
      error: {
        message: err.message
      }
    })
  }
})
app.get('/api/health', (_, res) => {
  res.json({ ok: true })
})

const PORT = 3001

app.listen(PORT, () => {
  console.log(`✓ Backend running on http://localhost:${PORT}`)
})
